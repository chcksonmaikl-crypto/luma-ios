import SwiftUI

// MARK: - Добавление ключа

struct AddKeyView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var key = ""
    @State private var provider: AIProvider = .openAI
    @State private var customBaseURL = ""
    @State private var isAmbiguous = false
    @State private var isChecking = false
    @State private var errorText: String?

    private var canSave: Bool {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty || isChecking { return false }
        if provider == .custom,
           customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Вставь API-ключ", text: $key)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Название (необязательно)", text: $name)
                } header: {
                    Text("Ключ")
                } footer: {
                    Text("Ключ проверяется запросом списка моделей и сохраняется только в Keychain этого устройства. В экспорт и логи он не попадает.")
                }

                Section {
                    Picker("Провайдер", selection: $provider) {
                        ForEach(AIProvider.allCases) { item in
                            Label(item.displayName, systemImage: item.symbolName)
                                .tag(item)
                        }
                    }
                    if isAmbiguous {
                        Label(
                            "По формату ключа провайдера определить нельзя — выбери его вручную. Например, ключи OpenAI, DeepSeek и Mistral выглядят похоже.",
                            systemImage: "questionmark.circle"
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    }
                    if provider == .custom {
                        TextField("https://example.com/v1", text: $customBaseURL)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                } header: {
                    Text("Провайдер")
                } footer: {
                    if provider == .custom {
                        Text("Укажи Base URL OpenAI-совместимого сервера, например https://example.com/v1. Приложение запросит /models и /chat/completions.")
                    } else {
                        Text("Адрес API: \(provider.defaultBaseURL)")
                    }
                }

                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }

                Section {
                    Button {
                        save()
                    } label: {
                        HStack {
                            Spacer()
                            if isChecking {
                                ProgressView()
                                    .padding(.trailing, 8)
                            }
                            Text(isChecking ? "Проверяю ключ..." : "Проверить и сохранить")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .disabled(!canSave)
                }
            }
            .navigationTitle("Новый ключ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                        .disabled(isChecking)
                }
            }
            .onChange(of: key) { _, newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if let detected = ProviderDetector.detect(key: trimmed) {
                    provider = detected
                    isAmbiguous = false
                } else {
                    isAmbiguous = !trimmed.isEmpty
                }
            }
        }
    }

    private func save() {
        isChecking = true
        errorText = nil
        Task {
            do {
                try await store.addProfile(
                    name: name,
                    key: key,
                    provider: provider,
                    customBaseURL: customBaseURL
                )
                dismiss()
            } catch {
                errorText = AppStore.message(for: error)
            }
            isChecking = false
        }
    }
}

// MARK: - Список ключей

struct KeysView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var showAddKey = false

    var body: some View {
        NavigationStack {
            Group {
                if store.profiles.isEmpty {
                    ContentUnavailableView(
                        "Нет ключей",
                        systemImage: "key",
                        description: Text("Добавь первый API-ключ, чтобы начать чат.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(store.profiles) { profile in
                                Button {
                                    store.selectProfile(profile.id)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: profile.provider.symbolName)
                                            .frame(width: 28)
                                            .foregroundStyle(.indigo)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(profile.name)
                                                .foregroundStyle(.primary)
                                            Text(profile.provider == .custom ? profile.baseURL : profile.provider.displayName)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if profile.id == store.selectedProfileID {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.indigo)
                                        }
                                    }
                                }
                            }
                            .onDelete { offsets in
                                offsets.map { store.profiles[$0].id }.forEach(store.deleteProfile)
                            }
                        } footer: {
                            Text("Свайп влево удаляет ключ из Keychain. Выбранный ключ используется для новых сообщений.")
                        }
                    }
                }
            }
            .navigationTitle("Ключи")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAddKey = true } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Добавить ключ")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .sheet(isPresented: $showAddKey) { AddKeyView() }
        }
    }
}

// MARK: - Настройки (этап 1: системный промпт)

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $store.systemPrompt)
                        .frame(minHeight: 110)
                } header: {
                    Text("Системный промпт")
                } footer: {
                    Text("Отправляется модели в начале каждого диалога. Темы, температура и остальные настройки появятся на этапе 3.")
                }

                Section("Сейчас выбрано") {
                    LabeledContent("Ключ", value: store.selectedProfile?.name ?? "—")
                    LabeledContent("Провайдер", value: store.selectedProfile?.provider.displayName ?? "—")
                    LabeledContent("Модель", value: store.selectedModelID ?? "—")
                }

                Section {
                    LabeledContent("Версия", value: "1.0 (этап 1)")
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }
}
