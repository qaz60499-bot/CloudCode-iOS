import Foundation

/// UI and App Intents share the host runtime. This facade owns no task queue,
/// credentials, execution backend or recovery loop.
@MainActor
public protocol LocalTaskEntryRuntime: AnyObject {
    var taskEntryReady: Bool { get }
    var taskEntryBusy: Bool { get }
    var taskEntryConfigurationBusy: Bool { get }
    var taskEntryUsesDirectProvider: Bool { get }
    var taskEntrySessionID: UUID { get }
    var taskEntryCurrentRunning: Bool { get }
    func taskEntrySubmit(_ text: String)
    func taskEntryStopCurrent()
}

public enum LocalTaskEntryError: Error, Equatable, LocalizedError {
    case notReady, busy, configurationBusy, directProviderRequired, invalidRequest, notAccepted, differentTask

    public var errorDescription: String? {
        switch self {
        case .notReady: return "Cloud Code 尚未完成启动，请打开 App 后再试。"
        case .busy: return "已有任务正在运行，请先查看或停止该任务。"
        case .configurationBusy: return "厂商配置正在保存，请等待完成。"
        case .directProviderRequired: return "请在 Cloud Code 选择并配置 HTTPS 厂商和模型。"
        case .invalidRequest: return "任务不能为空，且不得超过 16 KB。"
        case .notAccepted: return "任务未启动，请在 Cloud Code 检查厂商、Key 和模型配置。"
        case .differentTask: return "当前会话与指定任务不一致，未发送停止操作。"
        }
    }
}

public struct LocalTaskEntryReceipt: Equatable, Sendable {
    public let sessionID: UUID
    /// Acceptance is deliberately separate from successful task completion.
    public let accepted: Bool
}

@MainActor
public enum LocalTaskEntry {
    public static func submit(_ request: String, to runtime: any LocalTaskEntryRuntime) throws -> LocalTaskEntryReceipt {
        guard runtime.taskEntryReady else { throw LocalTaskEntryError.notReady }
        guard !runtime.taskEntryBusy else { throw LocalTaskEntryError.busy }
        guard !runtime.taskEntryConfigurationBusy else { throw LocalTaskEntryError.configurationBusy }
        guard runtime.taskEntryUsesDirectProvider else { throw LocalTaskEntryError.directProviderRequired }
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 16_384, !text.contains("\0") else {
            throw LocalTaskEntryError.invalidRequest
        }
        runtime.taskEntrySubmit(text)
        guard runtime.taskEntryCurrentRunning else { throw LocalTaskEntryError.notAccepted }
        return LocalTaskEntryReceipt(sessionID: runtime.taskEntrySessionID, accepted: true)
    }

    public static func stop(_ sessionID: UUID, in runtime: any LocalTaskEntryRuntime) throws -> Bool {
        guard runtime.taskEntryReady else { throw LocalTaskEntryError.notReady }
        guard runtime.taskEntrySessionID == sessionID else { throw LocalTaskEntryError.differentTask }
        guard runtime.taskEntryCurrentRunning else { return false }
        runtime.taskEntryStopCurrent()
        return true
    }
}
