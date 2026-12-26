import SwiftUI
import TokenDiaryCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppUpdater.self) private var updater

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("菜单栏显示", selection: $model.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { Text($0.name).tag($0) }
                }
                Toggle("登录时打开", isOn: $model.opensAtLogin)
            }
            Section {
                Toggle("计入缓存读取", isOn: $model.countsCacheReads)
            } footer: {
                Text("每次对话都会重新读一遍上下文，这部分数量很大但便宜。关掉后更接近真正新产生的用量。")
            }
            Section("剩余额度") {
                LabeledContent("Claude Code") {
                    switch model.bridge {
                    case .connected: Text("已接入")
                    case .notConnected: Button("接入…") { model.connectClaude() }
                    case .movedAway: Button("重新接入…") { model.connectClaude() }
                    }
                }
                LabeledContent("Codex 程序") {
                    HStack {
                        Text(model.codexPath.isEmpty ? "自动查找" : model.codexPath).lineLimit(1).truncationMode(.middle)
                        if !model.codexPath.isEmpty { Button("恢复自动") { model.codexPath = "" } }
                        Button("选择…") { model.chooseCodex() }
                    }
                }
            }
            if updater.isAvailable {
                Section("软件更新") {
                    LabeledContent("当前版本 \(updater.currentVersion)") { CheckForUpdatesButton(updater: updater) }
                    Toggle("自动检查更新", isOn: Binding(get: { updater.checksAutomatically }, set: updater.setChecksAutomatically))
                    Toggle("自动下载并安装", isOn: Binding(get: { updater.downloadsAutomatically }, set: updater.setDownloadsAutomatically))
                        .disabled(!updater.checksAutomatically)
                }
            }
            Section {} footer: {
                Text("统计只读取 token 数量、模型和项目位置，全部存在这台 Mac 上。")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
