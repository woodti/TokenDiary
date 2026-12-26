import Foundation
import TokenUsageCore

// 被 Claude Code 当作状态栏命令调用时，只存额度，不启动界面。
if ClaudeBridge.runIfRequested(CommandLine.arguments) { exit(0) }
TokenUsageApp.main()
