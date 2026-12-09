import SwiftUI
import AppKit

@main
struct LiteZipApp: App {
    @StateObject private var state = AppState()

    init() {
        // 界面是固定浅色设计（白色卡片 + 深色文字）。系统处于深色模式时，
        // 原生控件文字会变成白色而“隐形”，因此整个应用固定为浅色外观。
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
    }

    var body: some Scene {
        WindowGroup("轻压") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 720, idealWidth: 780, minHeight: 580, idealHeight: 660)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("设置…") { state.showSettings = true }
                    .keyboardShortcut(",", modifiers: [.command])
            }
        }
    }
}
