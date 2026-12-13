import Foundation

/// Нарезка текста на куски под лимит запроса облачного переводчика.
///
/// Зависит только от Foundation — логику можно прогнать без сборки приложения,
/// см. `Tools/SelfCheck.swift`.
enum TextChunker {
    /// MyMemory отвечает 403 на запрос длиннее 500 символов.
    /// Берём с запасом: перевод не должен падать из-за пограничного случая.
    static let defaultLimit = 480

    /// Кусок текста плюс исходный whitespace сразу после него. Сервисы
    /// обрезают ответ, а склеивающая сторона дописывает `trailing` к
    /// переводу — так переносы абзацев не теряются на длинном тексте.
    struct Piece: Equatable {
        let text: String
        let trailing: String
    }

    enum LengthUnit {
        case characters
        case utf8Bytes

        func length(of string: String) -> Int {
            switch self {
            case .characters: string.count
            case .utf8Bytes: string.utf8.count
            }
        }
    }

    /// Режет по границам предложений, длинные предложения — по словам.
    /// Слово длиннее лимита рвётся по символам, иначе оно потерялось бы целиком.
    static func chunks(_ text: String, limit: Int = defaultLimit, unit: LengthUnit = .characters) -> [String] {
        pieces(text, limit: limit, unit: unit).map(\.text)
    }

    /// Та же нарезка, что `chunks`, но с исходным whitespace после каждого куска.
    static func pieces(_ text: String, limit: Int = defaultLimit, unit: LengthUnit = .characters) -> [Piece] {
        guard limit > 0 else { return [] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard unit.length(of: trimmed) > limit else { return [Piece(text: trimmed, trailing: "")] }

        var result: [Piece] = []
        var current = ""

        func appendTrailing(_ whitespace: String) {
            guard !whitespace.isEmpty, let last = result.popLast() else { return }
            result.append(Piece(text: last.text, trailing: last.trailing + whitespace))
        }

        func flush() {
            let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty, let range = current.range(of: piece) {
                let leading = String(current[..<range.lowerBound])
                appendTrailing(leading)
                result.append(Piece(text: piece, trailing: String(current[range.upperBound...])))
            } else if !current.isEmpty {
                appendTrailing(current)
            }
            current = ""
        }

        for sentence in sentences(of: trimmed) {
            if unit.length(of: sentence) > limit {
                flush()
                splitLongPiece(sentence, limit: limit, unit: unit, into: &result)
                continue
            }
            if unit.length(of: current) + unit.length(of: sentence) > limit {
                flush()
            }
            current += sentence
        }
        flush()
        return result
    }

    /// Предложения вместе с завершающими пробелами, чтобы склейка не слипалась.
    private static func sentences(of text: String) -> [String] {
        var result: [String] = []
        text.enumerateSubstrings(
            in: text.startIndex..<text.endIndex,
            options: [.bySentences, .substringNotRequired]
        ) { _, range, enclosingRange, _ in
            result.append(String(text[enclosingRange]))
            _ = range
        }
        return result.isEmpty ? [text] : result
    }

    private static func splitLongPiece(_ piece: String, limit: Int, unit: LengthUnit, into result: inout [Piece]) {
        var current = ""
        var separator = ""

        func appendTrailingToLast(_ whitespace: String) {
            guard !whitespace.isEmpty, let last = result.popLast() else { return }
            result.append(Piece(text: last.text, trailing: last.trailing + whitespace))
        }

        for (word, trailing) in words(of: piece) {
            if word.isEmpty {
                separator += trailing
                continue
            }
            if unit.length(of: word) > limit {
                if !current.isEmpty {
                    result.append(Piece(text: current, trailing: separator))
                    current = ""
                } else {
                    appendTrailingToLast(separator)
                }
                let parts = splitByCharacters(word, limit: limit, unit: unit)
                for (index, part) in parts.enumerated() {
                    let partTrailing = index == parts.count - 1 ? trailing : ""
                    result.append(Piece(text: part, trailing: partTrailing))
                }
                separator = ""
                continue
            }
            if current.isEmpty {
                appendTrailingToLast(separator)
                current = word
            } else {
                let candidate = current + separator + word
                if unit.length(of: candidate) > limit {
                    result.append(Piece(text: current, trailing: separator))
                    current = word
                } else {
                    current = candidate
                }
            }
            separator = trailing
        }
        if !current.isEmpty {
            result.append(Piece(text: current, trailing: separator))
        } else {
            appendTrailingToLast(separator)
        }
    }

    /// Слово + идущий за ним пробельный прогон. Whitespace режет и абзацы,
    /// и обычные пробелы — раньше «слово\nслово» считалось одним словом
    /// и при длинном предложении летело в splitByCharacters целиком.
    private static func words(of piece: String) -> [(text: String, trailing: String)] {
        var result: [(text: String, trailing: String)] = []
        var index = piece.startIndex
        while index < piece.endIndex {
            var end = index
            while end < piece.endIndex, !piece[end].isWhitespace {
                end = piece.index(after: end)
            }
            var trailEnd = end
            while trailEnd < piece.endIndex, piece[trailEnd].isWhitespace {
                trailEnd = piece.index(after: trailEnd)
            }
            result.append((text: String(piece[index..<end]), trailing: String(piece[end..<trailEnd])))
            index = trailEnd
        }
        return result
    }

    private static func splitByCharacters(_ word: String, limit: Int, unit: LengthUnit) -> [String] {
        var result: [String] = []
        switch unit {
        case .characters:
            var index = word.startIndex
            while index < word.endIndex {
                let end = word.index(index, offsetBy: limit, limitedBy: word.endIndex) ?? word.endIndex
                result.append(String(word[index..<end]))
                index = end
            }
        case .utf8Bytes:
            var current = ""
            var currentBytes = 0
            for ch in word {
                let chBytes = ch.utf8.count
                if !current.isEmpty, currentBytes + chBytes > limit {
                    result.append(current)
                    current = String(ch)
                    currentBytes = chBytes
                } else {
                    current.append(ch)
                    currentBytes += chBytes
                }
            }
            if !current.isEmpty { result.append(current) }
        }
        return result
    }
}
