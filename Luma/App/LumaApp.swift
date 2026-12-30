import SwiftUI
import SwiftData

@main
struct LumaApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            ChatView()
                .environmentObject(store)
                .tint(.indigo)
        }
        .modelContainer(for: [ChatSession.self, MessageEntity.self])
    }
}
