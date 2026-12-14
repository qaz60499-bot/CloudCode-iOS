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
#if DEBUG
                            // Deterministic UI-test seams; excluded from release builds.
                            let arguments = ProcessInfo.processInfo.arguments
                            if arguments.contains("--ui-test-retryable-task-failure") {
                                model.seedRetryableTaskFailureForUITesting()
                            }
                            if arguments.contains("--ui-test-shortcut-failure"),
                               let url = URL(string: "cloudcode://siri/request?token=invalid") {
                                launcher.handleOpenURL(url)
                            }
#endif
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
                guard let model = launcher.model else { return }
                switch phase {
                case .background:
                    model.suspendForBackground()
                case .active:
                    model.refreshAfterForeground()
                case .inactive:
                    model.prepareForBackgroundTransition()
                @unknown default:
                    break
                }
            }
            .alert("快捷指令未执行", isPresented: Binding(
                get: { launcher.shortcutError != nil },
                set: { isPresented in
                    if !isPresented { launcher.dismissShortcutError() }
                }
            )) {
                Button("知道了", role: .cancel) { launcher.dismissShortcutError() }
            } message: {
                Text(launcher.shortcutError ?? "快捷指令没有发送任务。请重新运行后重试。")
            }
        }
    }
}

@MainActor
private final class CloudCodeAppLauncher: ObservableObject {
    @Published private(set) var model: CloudCodeViewModel?
    @Published private(set) var shortcutError: String?
    private var didStart = false
    private var pendingSiriRequest: String?

    func handleOpenURL(_ url: URL) {
        guard SiriRequestHandoffStore.isRequestURL(url) else { return }
        guard let defaults = UserDefaults(suiteName: CloudCodeShareInboxStore.appGroupIdentifier) else {
            shortcutError = "Cloud Code 的共享请求通道不可用，任务未发送。请重新打开 App 后重试。"
            return
        }
        let inbox = SiriRequestHandoffStore(defaults: defaults)
        let result = inbox.consumeResult(from: url)
        guard case .success(let request) = result else {
            if case .failure(let failure) = result {
                shortcutError = failure.localizedDescription
            }
            return
        }
        shortcutError = nil
        guard let model else {
            pendingSiriRequest = request
            return
        }
        model.sendSiriRequest(request)
    }

    func dismissShortcutError() {
        shortcutError = nil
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

            let model: CloudCodeViewModel
            if let activeRuntime = CloudCodeViewModel.activeRuntime {
                model = activeRuntime
            } else {
                let startupBreadcrumbs = StartupBreadcrumbStore()
                let startupRunID = startupBreadcrumbs.beginRun(initialStage: "app.main.enter")
                startupBreadcrumbs.append(runID: startupRunID, stage: "firstScene.visibleWindow")
                let newModel = CloudCodeViewModel(
                    startupBreadcrumbStore: startupBreadcrumbs,
                    startupRunID: startupRunID
                )
                CloudCodeViewModel.installActiveRuntime(newModel)
                model = newModel
            }
            self.model = model
            if let request = pendingSiriRequest {
                pendingSiriRequest = nil
                model.sendSiriRequest(request)
            }
        }
    }
}
