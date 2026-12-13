import AppKit
import Vision
import ImageIO
import UniformTypeIdentifiers

/// OCR из картинок без разрешения «Запись экрана»: источник пикселей —
/// буфер обмена (системный скриншот ⇧⌃⌘4, копирование изображения из
/// любого приложения) и файл, брошенный на панель. Распознавание —
/// Apple Vision, локально; текст попадает в обычный боевой перевод.
@MainActor
enum ImageOCRManager {
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "bmp", "gif", "webp",
    ]

    /// Есть ли в буфере картинка и только картинка. Копия текста, где
    /// рядом лежит изображение (страница браузера с картинкой), не
    /// считается: иначе каждый ⌘C в браузере поднимал бы бейдж.
    /// Файловые URL проверяем первыми: Finder кладёт `.tiff`-иконку рядом с
    /// любым файлом (в т.ч. `.pdf`/`.zip`) и `.string` с именем файла.
    static func hasImage(_ pb: NSPasteboard) -> Bool {
        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return urls.contains { imageExtensions.contains($0.pathExtension.lowercased()) }
        }
        guard let items = pb.pasteboardItems, !items.isEmpty else { return false }
        let imagePayloads: Set<NSPasteboard.PasteboardType> = [.png, .tiff]
        for item in items {
            let types = Set(item.types)
            if types.contains(.string) { continue }
            if !types.isDisjoint(with: imagePayloads) { return true }
        }
        return false
    }

    /// Вытаскивает изображение из буфера: файл по URL (раньше `.tiff`,
    /// чтобы не подхватить иконку Finder вместо самого фото) или сырой png/tiff.
    static func imageData(from pb: NSPasteboard) -> Data? {
        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            guard let file = urls.first(where: { imageExtensions.contains($0.pathExtension.lowercased()) })
            else { return nil }
            return try? Data(contentsOf: file)
        }
        return pb.data(forType: .png) ?? pb.data(forType: .tiff)
    }

    static func isImageData(_ data: Data) -> Bool {
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        guard let source, CGImageSourceGetCount(source) > 0 else { return false }
        return true
    }

    /// Распознавание в фоновом потоке: Vision-блокирующий вызов не должен
    /// подергивать main во время анимации панели.
    nonisolated static func recognize(_ data: Data) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: syncRecognize(data))
            }
        }
    }

    private nonisolated static func syncRecognize(_ data: Data) -> String? {
        // Порядок = приоритет подсказок Vision; локально, чтобы не тянуть
        // main-акторный state enum'а в фоновый поток.
        let languages = ["ru-RU", "en-US", "uk-UA", "de-DE", "fr-FR", "es-ES", "zh-Hans", "ja-JP", "ko-KR"]
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.012

        // VNImageRequestHandler(data:) учитывает EXIF-ориентацию (портретные фото с iPhone).
        let handler = VNImageRequestHandler(data: data, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }
        guard let observations = request.results, !observations.isEmpty
        else { return nil }

        // Порядок чтения: сверху вниз, в пределах одной строки — слева
        // направо. Строку склеиваем по реальному пересечению Y-интервалов,
        // а не по 1.2 * maxHeight (обычный интерлиньяж 1.05–1.18x сливал соседние строки).
        struct Piece {
            let minY: CGFloat
            let maxY: CGFloat
            let midY: CGFloat
            let height: CGFloat
            let x: CGFloat
            let text: String
        }
        let pieces: [Piece] = observations.compactMap { observation in
            guard let top = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            let h = max(box.height, 0.005)
            return Piece(minY: box.minY, maxY: box.minY + h, midY: box.midY, height: h, x: box.minX, text: top.string)
        }
        .sorted { $0.midY != $1.midY ? $0.midY > $1.midY : $0.x < $1.x }

        var lines: [[Piece]] = []
        for piece in pieces {
            if var last = lines.last, let head = last.first {
                let overlap = min(head.maxY, piece.maxY) - max(head.minY, piece.minY)
                if overlap > min(head.height, piece.height) * 0.4 {
                    last.append(piece)
                    lines[lines.count - 1] = last
                    continue
                }
            }
            lines.append([piece])
        }
        let text = lines
            .map { line in line.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
