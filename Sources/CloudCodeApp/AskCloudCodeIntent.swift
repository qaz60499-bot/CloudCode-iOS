import AppIntents
import CloudCodeCore
import Foundation

struct AskCloudCodeIntent: AppIntent {
    static let title: LocalizedStringResource = "让 Cloud Code 执行任务"
    static let description = IntentDescription("在后台把请求交给 Cloud Code 的 Agent，并沿用现有本机工具策略。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "任务内容", description: "请告诉 Cloud Code 要做什么。")
    var request: String

    static var parameterSummary: some ParameterSummary {
        Summary("让 Cloud Code 执行 \(\.$request)")
    }

    func perform() async throws -> some IntentResult {
        let model = await MainActor.run {
            if let activeRuntime = CloudCodeViewModel.activeRuntime {
                return activeRuntime
            }
            return CloudCodeViewModel(backgroundIntentRuntime: true)
        }
        let response = try await model.executeSiriRequest(request)
        return .result(dialog: "\(response)")
    }
}

struct CloudCodeAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskCloudCodeIntent(),
            phrases: ["让 \(.applicationName) 执行 \(\.$request)"],
            shortTitle: "Cloud Code 任务",
            systemImageName: "waveform"
        )
    }
}
