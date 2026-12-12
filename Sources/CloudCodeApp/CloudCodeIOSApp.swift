import SwiftUI
import CloudCodeCore

@main
struct CloudCodeIOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var launcher = CloudCodeAppLauncher()

    var body: some Scene {
        WindowGroup {
            Group {
                if let model = launcher.model {
                    ContentView(model: model)
                        .task {
                            model.bootstrap()
                        }
                } else {
                    ProgressView("正在启动 Cloud Code…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemBackground))
                }
            }
            .onAppear {
                launcher.startIfNeeded()
            }
            .onOpenURL { url in
                launcher.handleOpenURL(url)
            }
            .onChange(of: scenePhase) { phase in
                switch phase {
                case .background:
                    launcher.model?.suspendForBackground()
                case .active:
                    launcher.handleAppActivation()
                    launcher.model?.refreshAfterForeground()
                case .inactive:
                    launcher.model?.prepareForBackgroundTransition()
                @unknown default:
                    break
                }
            }
        }
    }
}

@MainActor
private final class CloudCodeAppLauncher: ObservableObject {
    @Published private(set) var model: CloudCodeViewModel?
    private var didStart = false
    private var pendingSiriRequest: String?
    private var pendingSiriFailure: String?
    private var siriHandoffPollTask: Task<Void, Never>?

    func handleAppActivation() {
        pollForPendingSiriHandoff()
    }

    func handleOpenURL(_ url: URL) {
        guard let defaults = UserDefaults(suiteName: CloudCodeShareInboxStore.appGroupIdentifier) else {
            presentSiriHandoffFailure("Cloud Code 的共享请求通道不可用；Siri 请求未执行，请重新运行快捷指令。")
            return
        }
        let inbox = SiriRequestHandoffStore(defaults: defaults)
        switch inbox.consumeResult(from: url) {
        case .ignored:
            return
        case .invalidOrMissingTicket:
            presentSiriHandoffFailure("Siri 请求票据无效或已丢失，请重新运行快捷指令。")
        case .expired:
            presentSiriHandoffFailure("Siri 请求已过期，尚未执行；请重新运行快捷指令。")
        case .request(let request):
            guard let model else {
                pendingSiriRequest = request
                return
            }
            model.sendSiriRequest(request)
        }
    }

    private func presentSiriHandoffFailure(_ message: String) {
        if let model {
            model.lastError = message
        } else {
            pendingSiriFailure = message
        }
    }

    func startIfNeeded() {
        guard !didStart else { return }
        didStart = true

        // RootHelper PC control is opt-in: PCControlBootstrap itself requires the explicit
        // --pc-control-bridge launch argument. Ordinary user launches expose no listener.
        PCControlBootstrap.startIfNeeded()

        // Render and commit a minimal SwiftUI shell before constructing the full runtime graph.
        // A single Task.yield() is not a first-frame guarantee: the main actor may resume before
        // CoreAnimation commits anything to screen. Keep a short launch-safe window so a device
        // crash in the heavier runtime cannot masquerade as a pre-UI/dyld failure.
        Task { @MainActor in
            await Task.yield()
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard model == nil else { return }

            let startupBreadcrumbs = StartupBreadcrumbStore()
            let startupRunID = startupBreadcrumbs.beginRun(initialStage: "app.main.enter")
            startupBreadcrumbs.append(runID: startupRunID, stage: "firstScene.visibleWindow")
            let model = CloudCodeViewModel(
                startupBreadcrumbStore: startupBreadcrumbs,
                startupRunID: startupRunID
            )
            self.model = model
            if let failure = pendingSiriFailure {
                pendingSiriFailure = nil
                model.lastError = failure
            }
            if let request = pendingSiriRequest {
                pendingSiriRequest = nil
                model.sendSiriRequest(request)
            }
            pollForPendingSiriHandoff()
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-test-task-failure") {
                model.seedTaskFailureForUITests(
                    retryable: ProcessInfo.processInfo.arguments.contains("--ui-test-retryable-task-failure")
                )
            }
#endif
        }
    }

    private func pollForPendingSiriHandoff() {
        siriHandoffPollTask?.cancel()
        siriHandoffPollTask = Task { @MainActor [weak self] in
            for _ in 0..<24 {
                guard let self, !Task.isCancelled else { return }
                if self.consumePendingSiriHandoff() {
                    self.siriHandoffPollTask = nil
                    return
                }
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                } catch {
                    return
                }
            }
            self?.siriHandoffPollTask = nil
        }
    }

    /// App Shortcuts open the app before running on iOS 16, so the ticket may be staged
    /// just after the initial activation callback. Poll briefly and consume it only once.
    private func consumePendingSiriHandoff() -> Bool {
        guard let defaults = UserDefaults(suiteName: CloudCodeShareInboxStore.appGroupIdentifier) else {
            return false
        }
        let inbox = SiriRequestHandoffStore(defaults: defaults)
        guard let result = inbox.consumePendingResult() else { return false }
        switch result {
        case .ignored:
            return true
        case .invalidOrMissingTicket:
            presentSiriHandoffFailure("Siri 请求票据无效或已丢失，请重新运行快捷指令。")
        case .expired:
            presentSiriHandoffFailure("Siri 请求已过期，尚未执行；请重新运行快捷指令。")
        case .request(let request):
            if let model {
                model.sendSiriRequest(request)
            } else {
                pendingSiriRequest = request
            }
        }
        return true
    }
}
