import SwiftUI

struct ModelPickerView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filteredModels: [AIModel] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return store.models }
        return store.models.filter {
            $0.id.lowercased().contains(query) || $0.name.lowercased().contains(query)
        }
    }

    private var groupedModels: [(String, [AIModel])] {
        let groups = Dictionary(grouping: filteredModels) { family(of: $0) }
        return groups.keys.sorted().map { ($0, groups[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                if store.isLoadingModels {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Загружаю модели из API...")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let error = store.errorMessage, store.models.isEmpty, !store.isLoadingModels {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.footnote)
                        Button("Повторить загрузку") {
                            Task { await store.loadModels(force: true) }
                        }
                    }
                }
                ForEach(groupedModels, id: \.0) { group, models in
                    Section(group) {
                        ForEach(models) { model in
                            Button {
                                store.selectModel(model.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(model.name)
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                        if model.name != model.id {
                                            Text(model.id)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if model.id == store.selectedModelID {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.indigo)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if filteredModels.isEmpty, !store.isLoadingModels, !store.models.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .searchable(text: $searchText, prompt: "Поиск модели")
            .navigationTitle("Модели")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await store.loadModels(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.isLoadingModels)
                    .accessibilityLabel("Обновить список моделей")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .task {
                await store.loadModels()
            }
        }
    }

    private func family(of model: AIModel) -> String {
        if let slash = model.id.firstIndex(of: "/") {
            return String(model.id[..<slash])
        }
        let lower = model.id.lowercased()
        if lower.hasPrefix("gpt") || lower.hasPrefix("chatgpt") || lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4") {
            return "GPT"
        }
        if lower.hasPrefix("claude") { return "Claude" }
        if lower.hasPrefix("gemini") { return "Gemini" }
        if lower.hasPrefix("llama") || lower.contains("llama") { return "Llama" }
        if lower.hasPrefix("deepseek") { return "DeepSeek" }
        if lower.hasPrefix("mistral") || lower.hasPrefix("codestral") || lower.hasPrefix("pixtral") { return "Mistral" }
        if lower.hasPrefix("grok") { return "Grok" }
        if lower.hasPrefix("qwen") || lower.contains("qwen") { return "Qwen" }
        return store.selectedProfile?.provider.displayName ?? "Модели"
    }
}
