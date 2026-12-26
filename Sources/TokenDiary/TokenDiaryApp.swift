import AppKit
import SwiftUI
import TokenDiaryCore

struct TokenDiaryApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel.shared
    @State private var updater = AppUpdater.shared

    var body: some Scene {
        Window("Token 日记", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1080, height: 780)
        .commands { AppCommands(model: model, updater: updater) }

        MenuBarExtra {
            MenuPanel().environment(model).environment(updater)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings { SettingsView().environment(model).environment(updater) }
    }
}

/// 主窗口打开时出现在程序坞，关掉后只留菜单栏。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if atLogin { DispatchQueue.main.async { Self.mainWindow?.close() } }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = (note.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                if let main = Self.mainWindow, closing == ObjectIdentifier(main) { NSApp.setActivationPolicy(.accessory) }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await AppModel.shared.refresh(quota: true) }
        }
        AppModel.shared.start()
        if AppModel.shared.isDemo { prepareScreenshots() }
    }

    private var panelWindow: NSWindow?

    /// 只在演示模式下用：--dark 强制深色，--panel 把菜单栏面板放进普通窗口。
    private func prepareScreenshots() {
        if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        guard CommandLine.arguments.contains("--panel") else { return }
        let window = NSWindow(contentViewController: NSHostingController(rootView: MenuPanel().environment(AppModel.shared).environment(AppUpdater.shared)))
        window.title = "菜单栏面板"
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        panelWindow = window
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    static var mainWindow: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true } }
}

struct AppCommands: Commands {
    @Bindable var model: AppModel
    var updater: AppUpdater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isAvailable { CheckForUpdatesButton(updater: updater) }
        }
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .importExport) {
            Button("分享卡片…") { model.isSharing = true }.keyboardShortcut("s", modifiers: [.command, .shift])
            Button("导出 CSV…") { model.exportCSV() }.keyboardShortcut("e")
        }
        CommandGroup(before: .toolbar) {
            Button("刷新") { Task { await model.refresh(quota: true) } }.keyboardShortcut("r")
            Divider()
            Picker("时间范围", selection: $model.range) {
                ForEach(Array(ReportRange.allCases.enumerated()), id: \.element) { index, range in
                    Text(range.name).tag(range).keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
            }
            .pickerStyle(.inline)
            Button("清除筛选") { model.filter = UsageFilter() }.keyboardShortcut(.delete).disabled(!model.filter.isActive)
            Toggle("计入缓存读取", isOn: $model.countsCacheReads).keyboardShortcut("k", modifiers: [.command, .shift])
            Divider()
        }
        CommandGroup(replacing: .help) {
            Link("使用说明", destination: AppModel.website)
            Link("反馈问题", destination: AppModel.website.appendingPathComponent("issues"))
        }
    }
}

struct MenuBarLabel: View {
    var model: AppModel
    var body: some View {
        Image(systemName: "chart.bar.fill")
        if let text = model.menuBarText { Text(text) }
    }
}
