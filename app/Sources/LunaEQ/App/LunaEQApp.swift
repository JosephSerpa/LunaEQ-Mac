import AppKit
import SwiftUI

@main
struct LunaEQApp: App {
    @Local private var store: ProfileStore
    @Local private var audio: AudioController
    @Local private var editor = EditorState()

    init() {
        Theme.registerFonts()
        let s = ProfileStore()
        _store = Local(wrappedValue: s)
        _audio = Local(wrappedValue: AudioController(store: s))
    }

    var body: some Scene {
        Window("Luna EQ", id: "main") {
            MainView()
                .environment(store)
                .environment(audio)
                .environment(editor)
                .frame(minWidth: 1100, minHeight: 720)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.saveNow()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 820)

        MenuBarExtra {
            MenuBarView()
                .environment(store)
                .environment(audio)
                .environment(editor)
        } label: {
            Image(systemName: store.settings.enabled ? "moon.fill" : "moon")
        }
        .menuBarExtraStyle(.window)
    }
}
