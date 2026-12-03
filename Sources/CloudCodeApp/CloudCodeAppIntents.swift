import AppIntents
import CloudCodeCore
import Foundation

@MainActor
enum CloudCodeIntentRuntime {
    private(set) static weak var model: CloudCodeViewModel?

    static func register(_ value: CloudCodeViewModel) { model = value }

    static func readyModel() async throws -> CloudCodeViewModel {
        // openAppWhenRun lets the existing scene initialize the sole runtime.
        // Never construct a second model or silently enqueue an unaccepted command.
        for _ in 0..<50 {
            try Task.checkCancellation()
            if let model, model.isReadyForTaskEntry { return model }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw LocalTaskEntryError.notReady
    }
}

extension CloudCodeViewModel: LocalTaskEntryRuntime {
    public var taskEntryReady: Bool { isReadyForTaskEntry }
    public var taskEntryBusy: Bool { !runningSessionIDs.isEmpty }
    public var taskEntryConfigurationBusy: Bool { isProviderKeyMutationInFlight }
    public var taskEntryUsesDirectProvider: Bool { selectedProviderBackend == .network }
    public var taskEntrySessionID: UUID { session.id }
    public var taskEntryCurrentRunning: Bool { isCurrentSessionRunning }

    public func taskEntrySubmit(_ text: String) {
        createNewSession()
        send(text)
    }

    public func taskEntryStopCurrent() { cancelCurrentTask() }
}

struct RunCloudCodeTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "运行 Cloud Code 任务"
    static var description = IntentDescription("使用手机中已配置的 HTTPS 厂商执行任务，沿用 App 的权限、确认和验证流程。")
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "任务") var request: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let runtime = try await CloudCodeIntentRuntime.readyModel()
        let receipt = try LocalTaskEntry.submit(request, to: runtime)
        return .result(value: receipt.sessionID.uuidString, dialog: "任务已启动，请在 Cloud Code 查看执行结果。")
    }
}

struct CloudCodeTaskStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "查看 Cloud Code 任务状态"
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let runtime = try await CloudCodeIntentRuntime.readyModel()
        let running = runtime.runningSessionIDs.map(\.uuidString).sorted()
        return .result(value: running.isEmpty ? "没有正在运行的任务。" : "正在运行：" + running.joined(separator: ", "))
    }
}

struct StopCloudCodeTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "停止 Cloud Code 任务"
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "任务 ID") var sessionID: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let id = UUID(uuidString: sessionID) else { throw LocalTaskEntryError.differentTask }
        let runtime = try await CloudCodeIntentRuntime.readyModel()
        let requested = try LocalTaskEntry.stop(id, in: runtime)
        return .result(value: requested ? "已请求停止；正在收束当前步骤。" : "该会话没有正在运行的任务。")
    }
}

struct CloudCodeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RunCloudCodeTaskIntent(), phrases: ["使用 \(.applicationName) 运行任务"], shortTitle: "运行任务", systemImageName: "play.circle")
        AppShortcut(intent: CloudCodeTaskStatusIntent(), phrases: ["查看 \(.applicationName) 任务状态"], shortTitle: "任务状态", systemImageName: "list.bullet")
    }
}
