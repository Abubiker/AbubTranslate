#!/bin/bash
set -euo pipefail

# Байтовое сравнение вместо локального: под UTF-8-локалью sort/uniq/comm
# складывают порядок по правилам языка и игнорируют пунктуацию — "Settings"
# и "Settings…" становятся равны, uniq -d репортит несуществующий дубликат,
# а comm врёт про недостающие ключи. Скрипт вызывается из build.sh под
# set -e, поэтому ложное срабатывание блокирует сборку целиком.
export LC_ALL=C

# Полнота локализаций: каждый ключ, который код передаёт в
# localizedString/appLocalizedString, должен быть объявлен в КАЖДОЙ
# .lproj/Localizable.strings.
#
# ЗАЧЕМ: пропущенный ключ не роняет сборку и не даёт ошибки в рантайме —
# localizedStringCore отдаёт value:key, то есть сам английский ключ. На
# русском интерфейсе это выглядит как один пункт меню, внезапно
# оставшийся английским среди переведённых соседей ("Cloud models
# (Yandex)" рядом с "Облачные модели (Azure)"). Заметно только глазами и
# только если открыть именно это меню именно на этом языке — поэтому
# проверка скриптом, а не вниманием.
#
# Обратную сторону (объявлен, но не используется) намеренно не проверяем:
# часть строк приходит из SwiftUI Text(LocalizedStringKey) и грепом по
# вызовам функций не ловится — такой чек давал бы ложные срабатывания.
#
# Запуск: bash Scripts/check-locales.sh

cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Ключи из кода. Учитываются только строковые литералы: localizedString(var)
# грепом не виден и проверке не подлежит.
grep -rhoE '(appLocalizedString|localizedString)\("([^"\\]|\\.)*"' --include='*.swift' Sources \
    | sed -E 's/^(appLocalizedString|localizedString)\("//; s/"$//' \
    | sort -u > "$work/used.txt"

echo "ключей в коде: $(wc -l < "$work/used.txt" | tr -d ' ')"

# Базовый набор ключей — en.lproj (включая SwiftUI LocalizedStringKey,
# которые не видны грепом по localizedString()).
grep -oE '^"([^"\\]|\\.)*"' "Sources/en.lproj/Localizable.strings" \
    | sed 's/^"//; s/"$//' | sort -u > "$work/en_keys.txt"
cat "$work/used.txt" "$work/en_keys.txt" | sort -u > "$work/required.txt"

failed=0
for file in Sources/*.lproj/Localizable.strings; do
    locale=$(basename "$(dirname "$file")" .lproj)

    # 1. Синтаксис .strings через plutil
    if ! plutil -lint "$file" >/dev/null 2>&1; then
        echo "FAIL $locale (plutil -lint)"
        plutil -lint "$file" || true
        failed=1
        continue
    fi

    # Ключ — левая часть строки "KEY" = "VALUE";
    grep -oE '^"([^"\\]|\\.)*"' "$file" | sed 's/^"//; s/"$//' | sort -u > "$work/$locale.txt"

    # 2. Дубликат ключа .strings не считает ошибкой — молча побеждает последний.
    duplicates=$(grep -oE '^"([^"\\]|\\.)*"' "$file" | sort | uniq -d)

    # 3. Все ключи из кода и из en.lproj должны присутствовать в каждой локали.
    missing=$(comm -23 "$work/required.txt" "$work/$locale.txt")

    # 4. Проверка паритета спецификаторов формата (%@, %ld, %lld, %.1f и т.д.)
    fmt_errors=$(python3 - "$file" <<'PY'
import re, subprocess, plistlib, sys
def load(p):
    return plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", p]))
pat = re.compile(r'%(?:\d+\$)?[0-9.]*(?:ll|l)?[@dDfsu]')
en = load("Sources/en.lproj/Localizable.strings")
loc = load(sys.argv[1])
for k, en_v in en.items():
    if k not in loc:
        continue
    if sorted(pat.findall(en_v)) != sorted(pat.findall(loc[k])):
        print(f"{k}: en={pat.findall(en_v)} != loc={pat.findall(loc[k])}")
PY
)

    if [ -n "$missing" ] || [ -n "$duplicates" ] || [ -n "$fmt_errors" ]; then
        echo "FAIL $locale"
        if [ -n "$missing" ]; then
            echo "  нет ключа:"
            printf '      %s\n' "$missing"
        fi
        if [ -n "$duplicates" ]; then
            echo "  дубликат:"
            printf '      %s\n' "$duplicates"
        fi
        if [ -n "$fmt_errors" ]; then
            echo "  несовпадение спецификаторов формата:"
            printf '      %s\n' "$fmt_errors"
        fi
        failed=1
    else
        echo "OK   $locale"
    fi
done

if [ "$failed" -ne 0 ]; then
    echo
    echo "Непереведённые ключи показываются пользователю как английский текст."
    exit 1
fi

echo "Локализации полные."
