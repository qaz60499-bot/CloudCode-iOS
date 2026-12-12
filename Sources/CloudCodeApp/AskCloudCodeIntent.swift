import AppIntents
import CloudCodeCore
import Foundation

struct AskCloudCodeIntent: AppIntent {
    static let title: LocalizedStringResource = "让 Cloud Code 执行任务"
    static let description = IntentDescription("把请求交给 Cloud Code 的 Agent，并沿用现有本机工具策略。")
    static var openAppWhenRun: Bool = true

    @Parameter(
        title: "任务内容",
        description: "请告诉 Cloud Code 要做什么。",
        requestValueDialog: "请告诉 Cloud Code 你希望执行什么任务。"
    )
    var request: String

    static var parameterSummary: some ParameterSummary {
        Summary("让 Cloud Code 执行 \(\.$request)")
    }

    func perform() async throws -> some IntentResult {
        guard let defaults = UserDefaults(suiteName: CloudCodeShareInboxStore.appGroupIdentifier) else {
            throw AskCloudCodeIntentError.sharedContainerUnavailable
        }
        let inbox = SiriRequestHandoffStore(defaults: defaults)
        _ = try inbox.stage(request)
        return .result()
    }
}

struct CloudCodeAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskCloudCodeIntent(),
            phrases: ["让 \(.applicationName) 执行任务"],
            shortTitle: "Cloud Code 任务",
            systemImageName: "waveform"
        )
    }
}

private enum AskCloudCodeIntentError: Error, LocalizedError {
    case sharedContainerUnavailable

    var errorDescription: String? {
        switch self {
        case .sharedContainerUnavailable:
            return "Cloud Code 的共享请求通道不可用，请打开 Cloud Code 后重试。"
        }
    }

    var recoverySuggestion: String? {
        "确认 Cloud Code 已安装并能正常打开，然后重新运行这个快捷指令。"
    }
}
