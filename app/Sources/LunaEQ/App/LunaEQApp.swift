import AppKit
import SwiftUI

@main
struct LunaEQApp: App {
    @State private var store: ProfileStore
    @State private var audio: AudioController
    @State private var editor = EditorState()

    init() {
        Theme.registerFonts()
        let s = ProfileStore()
        _store = State(initialValue: s)
        _audio = State(initialValue: AudioController(store: s))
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
        } label: {
            Image(systemName: store.settings.enabled ? "slider.vertical.3" : "speaker.wave.2")
        }
        .menuBarExtraStyle(.window)
    }
}
