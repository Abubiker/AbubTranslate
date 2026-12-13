import Foundation

/// Запасной переводчик на случай, когда системный движок не умеет пару языков
/// (финский, чешский и прочие, которых нет в Apple Translation).
///
/// MyMemory: без ключа и без привязки карты, 5000 слов в сутки анонимно и
/// 50 000 при указании почты. Взамен — лимит 500 символов на запрос, поэтому
/// длинный текст режется `TextChunker` и склеивается обратно.
///
/// ВАЖНО: это сетевой запрос. Текст покидает устройство.
struct CloudTranslator {
    enum Failure: LocalizedError {
        case quotaExceeded
        case service(String)
        case serverError(Int, String)
        case badResponse

        var errorDescription: String? {
            // appLocalizedString(_:), не String(localized:) —
            // вне тела View игнорирует .environment(\.locale:).
            switch self {
            case .quotaExceeded:
                appLocalizedString("Daily cloud translation quota is used up")
            case .service(let message), .serverError(_, let message):
                message
            case .badResponse:
                appLocalizedString("Cloud translator returned an unexpected response")
            }
        }
    }

    /// Необязательная почта — поднимает суточный лимит с 5 000 до 50 000 слов.
    var contactEmail: String?

    private let endpoint = URL(string: "https://api.mymemory.translated.net/get")!

    var providerName: String { "MyMemory" }

    func translate(_ text: String, from source: String, to target: String) async throws -> String {
        var parts: [String] = []
        for piece in TextChunker.pieces(text, limit: TextChunker.defaultLimit, unit: .utf8Bytes) {
            try Task.checkCancellation()
            let translated = try await translateChunk(piece.text, from: source, to: target)
            parts.append(translated + piece.trailing)
        }
        return parts.joined()
    }

    func translateChunk(
        _ chunk: String,
        from source: String,
        to target: String
    ) async throws -> String {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "q", value: chunk),
            URLQueryItem(name: "langpair", value: "\(source)|\(target)"),
        ]
        if let email = contactEmail?.trimmingCharacters(in: .whitespaces), !email.isEmpty {
            items.append(URLQueryItem(name: "de", value: email))
        }
        components.queryItems = items

        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20

        let (data, response) = try await TranslationHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.badResponse }

        let decoded = try? JSONDecoder().decode(Payload.self, from: data)
        let details = decoded?.responseDetails ?? ""

        // 5xx всегда транзиентен независимо от того, пришёл ли JSON-конверт.
        if (500...599).contains(http.statusCode) {
            throw Failure.serverError(http.statusCode, details.isEmpty ? "MyMemory (\(http.statusCode))" : details)
        }

        // Лимит запросов MyMemory отдаёт и кодом 429, и текстом внутри 200.
        // Исключаем "QUERY LENGTH LIMIT" — это ошибка длины, а не дневная квота.
        let upperDetails = details.uppercased()
        let isQuotaDetail = upperDetails.contains("ALL AVAILABLE FREE TRANSLATIONS")
            || upperDetails.contains("USAGELIMIT")
            || (upperDetails.contains("LIMIT") && !upperDetails.contains("LENGTH LIMIT"))
        if http.statusCode == 429 || isQuotaDetail {
            throw Failure.quotaExceeded
        }
        guard let decoded, decoded.responseStatus.intValue == 200 else {
            throw details.isEmpty ? Failure.badResponse : Failure.service(details)
        }
        let result = decoded.responseData?.translatedText ?? ""
        guard !result.isEmpty else { throw Failure.badResponse }
        if result.uppercased().hasPrefix("MYMEMORY WARNING:") {
            throw Failure.quotaExceeded
        }
        return result
    }

    // MARK: - Ответ сервиса

    private struct Payload: Decodable {
        struct ResponseData: Decodable { let translatedText: String? }
        /// responseStatus приходит то числом, то строкой — принимаем оба.
        struct LooseInt: Decodable {
            let intValue: Int
            init(intValue: Int) { self.intValue = intValue }
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let value = try? container.decode(Int.self) {
                    intValue = value
                } else if let text = try? container.decode(String.self), let value = Int(text) {
                    intValue = value
                } else {
                    intValue = -1
                }
            }
        }
        let responseData: ResponseData?
        let responseStatus: LooseInt
        let responseDetails: String?

        enum CodingKeys: String, CodingKey {
            case responseData, responseStatus, responseDetails
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            responseData = try? container.decodeIfPresent(ResponseData.self, forKey: .responseData)
            responseStatus = (try? container.decode(LooseInt.self, forKey: .responseStatus)) ?? LooseInt(intValue: -1)
            responseDetails = try? container.decodeIfPresent(String.self, forKey: .responseDetails)
        }
    }
}
