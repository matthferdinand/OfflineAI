import SwiftUI
import UIKit

@main
struct OfflineAIChatApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: AppStore
    @State private var library: ModelLibrary
    @State private var chat: ChatController
    @State private var lock: AppLock

    init() {
        let store = AppStore()
        let library = ModelLibrary()
        let lock = AppLock()
        lock.start(enabled: store.settings.lockEnabled)
        _store = State(initialValue: store)
        _library = State(initialValue: library)
        _chat = State(initialValue: ChatController(store: store, library: library))
        _lock = State(initialValue: lock)
    }

    var body: some Scene {
        WindowGroup {
            CharacterListView()
                .opacity(lock.isLocked ? 0 : 1)
                .environment(store)
                .environment(library)
                .environment(chat)
                .environment(lock)
                .onAppear { lock.scenePhaseChanged(to: .active) }
                .onReceive(NotificationCenter.default.publisher(
                    for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    chat.noteMemoryWarning()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            lock.scenePhaseChanged(to: phase)
            // iOS kills apps that use the GPU in the background.
            if phase == .background {
                chat.stop(reason: "the app went to the background")
            }
            if phase == .active { library.refresh() }
        }
    }
}
