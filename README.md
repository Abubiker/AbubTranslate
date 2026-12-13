# AbubTranslate

Select text in any macOS app, press `⌥⇧T`, read the translation.

Runs on Apple Translation — on device, no key, no network. Plug in DeepL,
Google, Azure, Yandex, LibreTranslate, MyMemory or any OpenAI-compatible
server, including one running on your own machine.

![CI](https://github.com/Abubiker/AbubTranslate/actions/workflows/ci.yml/badge.svg) ![platform](https://img.shields.io/badge/macOS-15%2B-black) ![swift](https://img.shields.io/badge/Swift-6-orange) ![license](https://img.shields.io/badge/license-GPL--3.0-blue)

[Читать по-русски](README.ru.md)

https://github.com/user-attachments/assets/44e77667-eb6e-4932-9e11-ad6d56ecd94a

![translating a selection](docs/demo-translate.gif)

`⌥⇧S` does the same for a screenshot or a photo of a page in the clipboard.
Apple Vision reads it on device, so no screen-recording permission:

![translating a screenshot](docs/demo-ocr.gif)

## Install

```bash
brew trust abubiker/tap     # Homebrew 6+ only
brew tap Abubiker/tap
brew install --cask abubtranslate
```

Or [download AbubTranslate.dmg](https://github.com/Abubiker/AbubTranslate/releases/latest/download/AbubTranslate.dmg) (macOS 15+, Apple Silicon).

Not notarized either way, so the first launch goes through System Settings →
Privacy & Security → Open Anyway.

## Shortcuts

| | |
|---|---|
| `⌥⇧T` | translate the selection |
| `⌥⇧Y` | speak the last translation |
| `⌥⇧S` | translate an image from the clipboard |

## Engines

| Engine | Runs | What it needs |
|---|---|---|
| Apple Translation | on device | built in, 22 languages |
| MyMemory | cloud | no key, 5,000 chars/day (50,000 with an email) |
| Azure Translator | cloud | key; F0 tier is 2M chars/month free |
| Google Translate | cloud | key; paid past the free allowance |
| DeepL | cloud | key; one-time 1M character credit |
| OpenAI-compatible | cloud or local | URL and model; Ollama, LM Studio, proxies |
| Yandex Cloud Translate | cloud | service account key, billed per character from the first one |
| LibreTranslate | cloud or local | instance URL; your own in docker needs no key |

Apple, a local OpenAI-compatible server and a self-hosted LibreTranslate send
nothing anywhere. The rest send the text to a third-party server.

The app's settings say where to get each key and have a button to test it.

## Permissions

Translating the selection needs Accessibility. If it is granted and still
does not work, a stale entry from an earlier build is in the way:

```bash
tccutil reset Accessibility com.opensource.abubtranslate
```

## License

GPL-3.0-only, full text in [LICENSE](LICENSE). A fork stays under GPL and
ships its sources. For use in a closed product there is a separate
commercial license — open an [issue](https://github.com/Abubiker/AbubTranslate/issues).

## Build

`./Scripts/build.sh` — that script, not bare `xcodebuild`. The comment at the
top of it explains why, and what to export before the first run.
