import Foundation
import CryptoKit

/// Дисковый кэш переводов: повторное выделение того же текста (или тот же
/// OCR-скриншот меню) отдаётся мгновенно и не жрёт квоту LLM/MyMemory.
/// Ключ — движок + пара + фиксированный источник + текст: смена любого
/// входа в решение обязана промахиваться мимо кэша.
/// Хранение — файл на запись в Application Support (не UserDefaults —
/// переводы весят килобайты, plist-бомбардировка defaults не для них),
/// LRU-зачистка по mtime при переполнении бюджета.
@MainActor
enum TranslationCache {
    private nonisolated static let ttl: TimeInterval = 90 * 24 * 3600
    private nonisolated static let budgetBytes = 20 * 1024 * 1024
    private nonisolated static let version = "v1"
    private nonisolated static let pruneEveryNWrites = 20

    private nonisolated static let ioQueue = DispatchQueue(
        label: "com.opensource.abubtranslate.cache",
        qos: .utility
    )
    private nonisolated(unsafe) static var writesSincePrune = 0

    private nonisolated static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("AbubTranslate/cache", isDirectory: true)
    }()

    static func key(
        engine: EngineMode,
        source: String,
        target: String,
        config: String = "",
        text: String
    ) -> String {
        let raw = config.isEmpty
            ? "\(version)\u{1f}\(engine.rawValue)\u{1f}\(source)\u{1f}\(target)\u{1f}\(text)"
            : "\(version)\u{1f}\(engine.rawValue)\u{1f}\(config)\u{1f}\(source)\u{1f}\(target)\u{1f}\(text)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func load(_ key: String) -> String? {
        let url = dir.appendingPathComponent(key)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              !entry.text.isEmpty
        else { return nil }
        guard Date().timeIntervalSince1970 - entry.ts < ttl else {
            ioQueue.async { try? FileManager.default.removeItem(at: url) }
            return nil
        }
        // Обновляем mtime в фоне — LRU-порядок сохраняется без блокировки main thread.
        ioQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        return entry.text
    }

    static func store(_ key: String, _ translation: String) {
        guard !translation.isEmpty else { return }
        let entry = Entry(text: translation, ts: Date().timeIntervalSince1970)
        ioQueue.async {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(entry)
                try data.write(to: dir.appendingPathComponent(key), options: .atomic)
            } catch {
                NSLog("AbubTranslate cache write failed: \(error.localizedDescription)")
            }
            writesSincePrune += 1
            if writesSincePrune >= pruneEveryNWrites {
                writesSincePrune = 0
                pruneIfNeededOnIOQueue()
            }
        }
    }

    static func clearAll() {
        ioQueue.async {
            try? FileManager.default.removeItem(at: dir)
            writesSincePrune = 0
        }
    }

    private struct Entry: Codable, Sendable {
        let text: String
        let ts: TimeInterval
    }

    private nonisolated static func pruneIfNeededOnIOQueue() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var total = 0
        var sized: [(url: URL, size: Int, mtime: Date)] = []
        for file in files {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize ?? 0
            total += size
            sized.append((file, size, values?.contentModificationDate ?? .distantPast))
        }
        guard total > budgetBytes else { return }
        for item in sized.sorted(by: { $0.mtime < $1.mtime }) {
            try? fm.removeItem(at: item.url)
            total -= item.size
            if total <= budgetBytes * 3 / 4 { break }
        }
    }
}
