import Foundation
import SwiftData
import Security

// MARK: - Провайдеры

enum AIProvider: String, Codable, CaseIterable, Identifiable {
    case openAI = "openai"
    case anthropic
    case gemini
    case openRouter = "openrouter"
    case groq
    case deepSeek = "deepseek"
    case mistral
    case xAI = "xai"
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Google Gemini"
        case .openRouter: return "OpenRouter"
        case .groq: return "Groq"
        case .deepSeek: return "DeepSeek"
        case .mistral: return "Mistral"
        case .xAI: return "xAI"
        case .custom: return "Свой сервер"
        }
    }

    var symbolName: String {
        switch self {
        case .openAI: return "sparkles"
        case .anthropic: return "a.circle"
        case .gemini: return "diamond"
        case .openRouter: return "arrow.triangle.branch"
        case .groq: return "bolt"
        case .deepSeek: return "water.waves"
        case .mistral: return "wind"
        case .xAI: return "x.circle"
        case .custom: return "server.rack"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .deepSeek: return "https://api.deepseek.com"
        case .mistral: return "https://api.mistral.ai/v1"
        case .xAI: return "https://api.x.ai/v1"
        case .custom: return ""
        }
    }
}

enum ProviderDetector {
    /// Возвращает провайдера, только если формат ключа однозначен.
    static func detect(key: String) -> AIProvider? {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("sk-ant-") { return .anthropic }
        if value.hasPrefix("sk-or-") { return .openRouter }
        if value.hasPrefix("gsk_") { return .groq }
        if value.hasPrefix("xai-") { return .xAI }
        if value.hasPrefix("AIza") { return .gemini }
        return nil
    }
}

func normalizedBaseURL(_ rawValue: String) -> String {
    var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    if !value.isEmpty, !value.contains("://") {
        value = "https://" + value
    }
    while value.hasSuffix("/") { value.removeLast() }
    for suffix in ["/chat/completions", "/models"] where value.hasSuffix(suffix) {
        value.removeLast(suffix.count)
        while value.hasSuffix("/") { value.removeLast() }
    }
    return value
}

// MARK: - Ключи и модели

struct KeyProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var provider: AIProvider
    var customBaseURL: String = ""

    var baseURL: String {
        provider == .custom ? normalizedBaseURL(customBaseURL) : provider.defaultBaseURL
    }
}

struct AIModel: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var name: String
}

struct ChatTurn {
    var role: String
    var content: String
}

// MARK: - Keychain

/// Сами ключи живут только здесь. В UserDefaults и SwiftData их нет,
/// поэтому они не попадут в экспорт и резервные копии.
enum KeychainStore {
    private static let service = "com.example.luma.apikeys"

    static func save(_ value: String, for profileID: UUID) -> Bool {
        let account = profileID.uuidString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard let data = value.data(using: .utf8) else { return false }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func load(for profileID: UUID) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }

    static func delete(for profileID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.uuidString
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Ошибки

enum APIError: LocalizedError {
    case invalidURL
    case http(status: Int, body: String)
    case server(String)
    case emptyModels
    case missingKey
    case missingModel
    case keychain

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Некорректный адрес сервера. Проверь Base URL в настройках ключа."
        case .http(let status, let body):
            switch status {
            case 400:
                return "Сервер отклонил запрос (400). Возможно, модель не поддерживает такой формат. \(body)"
            case 401, 403:
                return "Ключ не подошёл (\(status)). Проверь, что ключ скопирован полностью и относится к выбранному провайдеру."
            case 402:
                return "Недостаточно средств на балансе провайдера (402). Пополни баланс и попробуй снова."
            case 404:
                return "Не нашёл модель или адрес API (404). Проверь Base URL и название модели."
            case 429:
                return "Превышен лимит запросов (429). Подожди немного или проверь лимиты и баланс у провайдера."
            case 500...599:
                return "Ошибка на стороне провайдера (\(status)). Попробуй ещё раз через минуту."
            default:
                return "Ошибка API \(status). \(body)"
            }
        case .server(let message):
            return message
        case .emptyModels:
            return "Сервер ответил, но не вернул ни одной доступной модели чата. Проверь провайдера и Base URL."
        case .missingKey:
            return "Сначала добавь API-ключ."
        case .missingModel:
            return "Сначала выбери модель."
        case .keychain:
            return "Не удалось сохранить ключ в Keychain. Попробуй ещё раз."
        }
    }
}

// MARK: - SwiftData: история чатов

@Model
final class ChatSession {
    var id: UUID = UUID()
    var title: String = "Новый чат"
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var providerRaw: String = AIProvider.openAI.rawValue
    var modelID: String = ""
    var keyProfileID: String = ""
    @Relationship(deleteRule: .cascade, inverse: \MessageEntity.chat)
    var messages: [MessageEntity] = []

    init(providerRaw: String, modelID: String, keyProfileID: String) {
        self.providerRaw = providerRaw
        self.modelID = modelID
        self.keyProfileID = keyProfileID
    }

    var sortedMessages: [MessageEntity] {
        messages.sorted { $0.createdAt < $1.createdAt }
    }
}

@Model
final class MessageEntity {
    var id: UUID = UUID()
    var role: String = "user"
    var content: String = ""
    var reasoning: String = ""
    var modelID: String = ""
    var createdAt: Date = Date()
    var chat: ChatSession?

    init(role: String, content: String, modelID: String = "") {
        self.role = role
        self.content = content
        self.modelID = modelID
    }
}
