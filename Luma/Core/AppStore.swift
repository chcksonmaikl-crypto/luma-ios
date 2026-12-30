import Foundation
import Combine
import SwiftData

@MainActor
final class AppStore: ObservableObject {
    @Published var profiles: [KeyProfile] = []
    @Published var selectedProfileID: UUID?
    @Published var modelsByProfile: [UUID: [AIModel]] = [:]
    @Published var selectedModelByProfile: [UUID: String] = [:]
    @Published var isLoadingModels = false
    @Published var isSending = false
    @Published var errorMessage: String?
    @Published var systemPrompt: String {
        didSet { UserDefaults.standard.set(systemPrompt, forKey: "systemPrompt") }
    }

    private var sendTask: Task<Void, Never>?

    init() {
        let defaults = UserDefaults.standard
        systemPrompt = defaults.string(forKey: "systemPrompt")
            ?? "Ты полезный помощник. Отвечай на языке пользователя."
        if let data = defaults.data(forKey: "keyProfiles"),
           let decoded = try? JSONDecoder().decode([KeyProfile].self, from: data) {
            profiles = decoded
        }
        if let raw = defaults.string(forKey: "selectedProfileID") {
            selectedProfileID = UUID(uuidString: raw)
        }
        if selectedProfileID == nil {
            selectedProfileID = profiles.first?.id
        }
        if let data = defaults.data(forKey: "selectedModels"),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            selectedModelByProfile = Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
        }
    }

    var selectedProfile: KeyProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    var models: [AIModel] {
        guard let id = selectedProfileID else { return [] }
        return modelsByProfile[id] ?? []
    }

    var selectedModelID: String? {
        guard let id = selectedProfileID else { return nil }
        return selectedModelByProfile[id]
    }

    // MARK: Ключи

    /// Ключ сохраняется только после успешной проверки запросом списка моделей.
    func addProfile(name: String, key: String, provider: AIProvider, customBaseURL: String) async throws {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = KeyProfile(
            name: trimmedName.isEmpty ? provider.displayName : trimmedName,
            provider: provider,
            customBaseURL: normalizedBaseURL(customBaseURL)
        )
        let fetched = try await ProviderAPI.fetchModels(profile: profile, key: trimmedKey)
        guard !fetched.isEmpty else { throw APIError.emptyModels }
        guard KeychainStore.save(trimmedKey, for: profile.id) else { throw APIError.keychain }
        profiles.append(profile)
        selectedProfileID = profile.id
        modelsByProfile[profile.id] = fetched
        selectedModelByProfile[profile.id] = Self.preferredModel(in: fetched)
        errorMessage = nil
        saveProfiles()
        saveSelections()
    }

    func selectProfile(_ id: UUID) {
        selectedProfileID = id
        saveSelections()
        Task { await loadModels() }
    }

    func deleteProfile(_ id: UUID) {
        KeychainStore.delete(for: id)
        profiles.removeAll { $0.id == id }
        modelsByProfile[id] = nil
        selectedModelByProfile[id] = nil
        if selectedProfileID == id {
            selectedProfileID = profiles.first?.id
        }
        saveProfiles()
        saveSelections()
        Task { await loadModels() }
    }

    func selectModel(_ modelID: String) {
        guard let profileID = selectedProfileID else { return }
        selectedModelByProfile[profileID] = modelID
        saveSelections()
    }

    func loadModels(force: Bool = false) async {
        guard let profile = selectedProfile else { return }
        if !force, let cached = modelsByProfile[profile.id], !cached.isEmpty { return }
        let key = KeychainStore.load(for: profile.id)
        guard !key.isEmpty else {
            errorMessage = APIError.missingKey.localizedDescription
            return
        }
        isLoadingModels = true
        defer { isLoadingModels = false }
        do {
            let fetched = try await ProviderAPI.fetchModels(profile: profile, key: key)
            guard !fetched.isEmpty else { throw APIError.emptyModels }
            modelsByProfile[profile.id] = fetched
            if selectedModelByProfile[profile.id] == nil {
                selectedModelByProfile[profile.id] = Self.preferredModel(in: fetched)
                saveSelections()
            }
            errorMessage = nil
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    private static func preferredModel(in models: [AIModel]) -> String? {
        let patterns = ["gpt-4o-mini", "gpt-4o", "claude-sonnet", "claude-3-5-sonnet",
                        "gemini-2.5-flash", "gemini-2.0-flash", "llama-3.3-70b",
                        "deepseek-chat", "mistral-large", "grok-4", "grok-3"]
        for pattern in patterns {
            if let match = models.first(where: { $0.id.lowercased().contains(pattern) }) {
                return match.id
            }
        }
        return models.first?.id
    }

    // MARK: Чат

    func send(text: String, chat: ChatSession, context: ModelContext) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return }
        let userMessage = MessageEntity(role: "user", content: trimmed)
        userMessage.chat = chat
        chat.messages.append(userMessage)
        context.insert(userMessage)
        if chat.title == "Новый чат" {
            chat.title = String(trimmed.prefix(42))
        }
        let assistant = MessageEntity(role: "assistant", content: "", modelID: selectedModelID ?? "")
        assistant.chat = chat
        chat.messages.append(assistant)
        context.insert(assistant)
        chat.updatedAt = Date()
        try? context.save()
        startStreaming(chat: chat, assistant: assistant, context: context)
    }

    func retry(chat: ChatSession, context: ModelContext) {
        guard !isSending else { return }
        if let last = chat.sortedMessages.last, last.role == "assistant" {
            chat.messages.removeAll { $0.id == last.id }
            context.delete(last)
        }
        guard chat.sortedMessages.last?.role == "user" else { return }
        let assistant = MessageEntity(role: "assistant", content: "", modelID: selectedModelID ?? "")
        assistant.chat = chat
        chat.messages.append(assistant)
        context.insert(assistant)
        chat.updatedAt = Date()
        try? context.save()
        startStreaming(chat: chat, assistant: assistant, context: context)
    }

    func stop() {
        sendTask?.cancel()
    }

    private func startStreaming(chat: ChatSession, assistant: MessageEntity, context: ModelContext) {
        isSending = true
        errorMessage = nil
        sendTask = Task {
            await perform(chat: chat, assistant: assistant, context: context)
            isSending = false
        }
    }

    private func perform(chat: ChatSession, assistant: MessageEntity, context: ModelContext) async {
        guard let profile = selectedProfile else {
            assistant.content = "⚠️ " + (APIError.missingKey.localizedDescription ?? "")
            errorMessage = APIError.missingKey.localizedDescription
            try? context.save()
            return
        }
        let key = KeychainStore.load(for: profile.id)
        guard !key.isEmpty else {
            assistant.content = "⚠️ " + (APIError.missingKey.localizedDescription ?? "")
            errorMessage = APIError.missingKey.localizedDescription
            try? context.save()
            return
        }
        guard let model = selectedModelID, !model.isEmpty else {
            assistant.content = "⚠️ " + (APIError.missingModel.localizedDescription ?? "")
            errorMessage = APIError.missingModel.localizedDescription
            try? context.save()
            return
        }
        chat.providerRaw = profile.provider.rawValue
        chat.modelID = model
        chat.keyProfileID = profile.id.uuidString
        assistant.modelID = model

        let history = chat.sortedMessages
            .filter { $0.id != assistant.id && !$0.content.isEmpty && !$0.content.hasPrefix("⚠️") }
            .map { ChatTurn(role: $0.role, content: $0.content) }

        do {
            try await ProviderAPI.stream(
                profile: profile, key: key, model: model,
                history: history, systemPrompt: systemPrompt
            ) { event in
                switch event {
                case .text(let chunk): assistant.content += chunk
                case .reasoning(let chunk): assistant.reasoning += chunk
                }
            }
            if Task.isCancelled {
                assistant.content += (assistant.content.isEmpty ? "" : "\n\n") + "[Остановлено]"
            } else if assistant.content.isEmpty {
                assistant.content = "(пустой ответ)"
            }
        } catch is CancellationError {
            assistant.content += (assistant.content.isEmpty ? "" : "\n\n") + "[Остановлено]"
        } catch let error as URLError where error.code == .cancelled {
            assistant.content += (assistant.content.isEmpty ? "" : "\n\n") + "[Остановлено]"
        } catch {
            let message = Self.message(for: error)
            assistant.content = "⚠️ " + message
            errorMessage = message
        }
        chat.updatedAt = Date()
        try? context.save()
    }

    static func message(for error: Error) -> String {
        if let apiError = error as? APIError {
            return apiError.localizedDescription
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "Нет соединения с интернетом. Проверь сеть и нажми «Повторить»."
            case .timedOut:
                return "Сервер слишком долго не отвечает. Нажми «Повторить»."
            case .cannotFindHost, .cannotConnectToHost:
                return "Не удалось подключиться к серверу. Проверь Base URL и интернет."
            default:
                return "Сетевая ошибка: \(urlError.localizedDescription)"
            }
        }
        return error.localizedDescription
    }

    // MARK: Сохранение метаданных (без ключей)

    private func saveProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: "keyProfiles")
        }
    }

    private func saveSelections() {
        let defaults = UserDefaults.standard
        defaults.set(selectedProfileID?.uuidString, forKey: "selectedProfileID")
        let raw = Dictionary(uniqueKeysWithValues: selectedModelByProfile.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: "selectedModels")
        }
    }
}
