import SwiftUI
import SwiftData
import UIKit

struct ChatView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \ChatSession.updatedAt, order: .reverse) private var chats: [ChatSession]

    @State private var selectedChatID: UUID?
    @State private var input = ""
    @State private var showChats = false
    @State private var showKeys = false
    @State private var showModels = false
    @State private var showSettings = false
    @State private var showAddKey = false
    @FocusState private var inputFocused: Bool

    private let suggestions = [
        "Придумай идею для выходных",
        "Объясни квантовые компьютеры простыми словами",
        "Напиши короткий стих про осень",
        "Помоги составить план изучения Swift"
    ]

    private var currentChat: ChatSession? {
        chats.first { $0.id == selectedChatID } ?? chats.first
    }

    var body: some View {
        Group {
            if store.profiles.isEmpty {
                onboarding
            } else {
                mainChat
            }
        }
        .sheet(isPresented: $showAddKey) { AddKeyView() }
        .sheet(isPresented: $showKeys) { KeysView() }
        .sheet(isPresented: $showModels) { ModelPickerView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showChats) {
            ChatsView(
                chats: chats,
                selectedChatID: $selectedChatID,
                onNew: { newChat() },
                onDelete: { deleteChats($0) }
            )
        }
        .onAppear {
            if selectedChatID == nil {
                selectedChatID = chats.first?.id
            }
            Task { await store.loadModels() }
        }
        .onChange(of: store.selectedModelID) { _, newValue in
            if let chat = currentChat, let newValue {
                chat.modelID = newValue
                try? context.save()
            }
        }
    }

    // MARK: Онбординг

    private var onboarding: some View {
        ZStack {
            background
            VStack(spacing: 18) {
                Spacer()
                Image(systemName: "sparkles")
                    .font(.system(size: 54, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("Luma AI")
                    .font(.largeTitle.bold())
                Text("Чат с ИИ через твои собственные API-ключи: OpenAI, Anthropic, Gemini, OpenRouter и другие. Ключ хранится только в Keychain этого айфона.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button {
                    showAddKey = true
                } label: {
                    Label("Добавить API-ключ", systemImage: "key.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 28)
                Spacer()
                Spacer()
            }
        }
    }

    // MARK: Основной чат

    private var mainChat: some View {
        NavigationStack {
            VStack(spacing: 0) {
                messagesView
                if let error = store.errorMessage {
                    errorBanner(error)
                }
                composer
            }
            .background(background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showChats = true } label: {
                        Image(systemName: "list.bullet")
                    }
                    .accessibilityLabel("Чаты")
                }
                ToolbarItem(placement: .principal) {
                    Button { showModels = true } label: {
                        HStack(spacing: 5) {
                            if store.isLoadingModels {
                                ProgressView().controlSize(.small)
                            }
                            Text(store.selectedModelID ?? "Выбрать модель")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 230)
                    }
                    .buttonStyle(.plain)
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { newChat() } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("Новый чат")
                    Menu {
                        Button { showKeys = true } label: {
                            Label("Ключи", systemImage: "key")
                        }
                        Button { showModels = true } label: {
                            Label("Модели", systemImage: "cpu")
                        }
                        Button { showSettings = true } label: {
                            Label("Настройки", systemImage: "gearshape")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
    }

    private var background: some View {
        ZStack {
            Color(.systemBackground)
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color.indigo.opacity(0.28), Color.teal.opacity(0.14), Color.clear]
                    : [Color.indigo.opacity(0.14), Color.teal.opacity(0.10), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .ignoresSafeArea()
    }

    private var messagesView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let chat = currentChat, !chat.sortedMessages.isEmpty {
                        ForEach(chat.sortedMessages) { message in
                            MessageView(message: message)
                                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        }
                    } else {
                        emptyState
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(16)
                .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85),
                           value: currentChat?.sortedMessages.count ?? 0)
            }
            .onChange(of: currentChat?.sortedMessages.last?.content) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: currentChat?.sortedMessages.last?.reasoning) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: currentChat?.sortedMessages.count) { _, _ in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Чем могу помочь?")
                .font(.title2.bold())
                .padding(.top, 48)
                .padding(.bottom, 8)
            ForEach(Array(suggestions.enumerated()), id: \.offset) { _, suggestion in
                Button {
                    submit(suggestion)
                } label: {
                    HStack {
                        Text(suggestion)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.primary.opacity(0.08))
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(error)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
            if currentChat != nil {
                Button("Повторить") {
                    if let chat = currentChat {
                        store.retry(chat: chat, context: context)
                    }
                }
                .font(.footnote.weight(.semibold))
            }
            Button {
                store.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("Скрыть ошибку")
        }
        .padding(12)
        .background(Color.orange.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var composer: some View {
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Сообщение...", text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .padding(.vertical, 9)
                if store.isSending {
                    Button {
                        store.stop()
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.red.gradient)
                            .clipShape(Circle())
                    }
                    .accessibilityLabel("Остановить генерацию")
                } else {
                    Button {
                        submit(input)
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(
                                LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
                            )
                            .clipShape(Circle())
                            .opacity(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.35 : 1)
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Отправить")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 27, style: .continuous)
                    .stroke(Color.primary.opacity(0.09))
            )
            Text("Ключ хранится в Keychain и отправляется только провайдеру.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: Действия

    private func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !store.isSending else { return }
        guard store.selectedProfile != nil else {
            showKeys = true
            return
        }
        guard store.selectedModelID != nil else {
            showModels = true
            Task { await store.loadModels() }
            return
        }
        let chat = currentChat ?? createChat()
        selectedChatID = chat.id
        input = ""
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        store.send(text: trimmed, chat: chat, context: context)
    }

    @discardableResult
    private func createChat() -> ChatSession {
        let chat = ChatSession(
            providerRaw: store.selectedProfile?.provider.rawValue ?? AIProvider.openAI.rawValue,
            modelID: store.selectedModelID ?? "",
            keyProfileID: store.selectedProfile?.id.uuidString ?? ""
        )
        context.insert(chat)
        selectedChatID = chat.id
        try? context.save()
        return chat
    }

    private func newChat() {
        if let chat = currentChat, chat.sortedMessages.isEmpty {
            selectedChatID = chat.id
        } else {
            createChat()
        }
        inputFocused = true
    }

    private func deleteChats(_ chatsToDelete: [ChatSession]) {
        for chat in chatsToDelete {
            if selectedChatID == chat.id {
                selectedChatID = nil
            }
            context.delete(chat)
        }
        try? context.save()
        if selectedChatID == nil {
            selectedChatID = chats.first { chat in !chatsToDelete.contains { $0.id == chat.id } }?.id
        }
    }
}

// MARK: - Сообщение

struct MessageView: View {
    let message: MessageEntity

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if message.role == "user" {
                Spacer(minLength: 44)
                Text(message.content)
                    .textSelection(.enabled)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 11)
                    .background(
                        LinearGradient(colors: [.indigo, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 8) {
                    if !message.reasoning.isEmpty {
                        DisclosureGroup {
                            Text(message.reasoning)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Label("Размышления", systemImage: "brain")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if message.content.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Думает...")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(message.content)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !message.content.isEmpty {
                        Button {
                            UIPasteboard.general.string = message.content
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            Label("Копировать", systemImage: "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(13)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                Spacer(minLength: 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.role == "user" ? .trailing : .leading)
        .contextMenu {
            Button {
                UIPasteboard.general.string = message.content
            } label: {
                Label("Копировать", systemImage: "doc.on.doc")
            }
        }
    }
}

// MARK: - Список чатов (этап 1: простой; папки и поиск — этап 2)

struct ChatsView: View {
    let chats: [ChatSession]
    @Binding var selectedChatID: UUID?
    let onNew: () -> Void
    let onDelete: ([ChatSession]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if chats.isEmpty {
                    ContentUnavailableView(
                        "Пока нет чатов",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("Нажми «Новый чат», чтобы начать.")
                    )
                } else {
                    List {
                        ForEach(chats) { chat in
                            Button {
                                selectedChatID = chat.id
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(chat.title)
                                            .lineLimit(1)
                                            .foregroundStyle(.primary)
                                        Text(chat.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if chat.id == selectedChatID {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.indigo)
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            onDelete(offsets.map { chats[$0] })
                        }
                    }
                }
            }
            .navigationTitle("Чаты")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        onNew()
                        dismiss()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("Новый чат")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
    }
}
