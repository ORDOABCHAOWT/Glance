import CodexTouchBarCore
import Foundation

@MainActor
final class AntigravityStore {
    enum DemoScenario: String { case standard, sixBuckets, eightBuckets }
    var onChange: ((DashboardSnapshot) -> Void)?
    private(set) var snapshot = DashboardSnapshot(provider: .antigravity)
    private(set) var isActive = false
    private(set) var isLoading = false
    private(set) var lastErrorCategory: String?
    static let staleInterval: TimeInterval = 120
    private let client: AntigravityUsageClient
    private var policy = ClaudeRefreshPolicy()
    private var timer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var generation = UUID()

    init(client: AntigravityUsageClient = AntigravityUsageClient()) { self.client = client }

    var isStale: Bool {
        !snapshot.modelQuotas.isEmpty && (snapshot.refreshError != nil ||
            Date().timeIntervalSince(snapshot.refreshedAt ?? .distantPast) > Self.staleInterval)
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        timer?.invalidate(); timer = nil
        guard active else { return }
        refresh(reason: .foreground)
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh(reason: .periodic) }
        }
    }

    func refresh(force: Bool = false, reason: ClaudeRefreshPolicy.Reason = .foreground) {
        guard isActive || force else { return }
        guard policy.begin(force ? .manual : reason, now: Date()) else { return }
        generation = UUID()
        let token = generation
        isLoading = true
        snapshot.isLoadingQuotas = true
        // Start the task before notifying observers, so a reentrant stop is safe.
        let client = self.client
        refreshTask = Task { [weak self] in
            let result: Result<[ModelQuotaGroup], Error>
            do { result = .success(try await client.fetch()) }
            catch { result = .failure(error) }
            guard let self, self.generation == token else { return }
            self.refreshTask = nil
            self.isLoading = false
            self.snapshot.isLoadingQuotas = false
            switch result {
            case .success(let groups):
                self.snapshot.modelQuotas = groups
                self.snapshot.refreshedAt = Date()
                self.snapshot.quotaSource = "Antigravity CLI"
                self.snapshot.refreshError = nil
                self.snapshot.refreshErrorCategory = nil
                self.lastErrorCategory = nil
                self.policy.finish(success: true, now: Date())
            case .failure(let error):
                let category = (error as? AntigravityUsageClient.ClientError)?.category ?? "invalid_response"
                self.lastErrorCategory = category
                self.snapshot.refreshErrorCategory = category
                self.snapshot.refreshError = Self.failureMessage(category)
                self.policy.finish(success: false, now: Date())
            }
            self.onChange?(self.snapshot)
        }
        onChange?(snapshot)
    }

    func stop() {
        timer?.invalidate(); timer = nil
        isActive = false
        generation = UUID()
        refreshTask?.cancel(); refreshTask = nil
        client.cancel()
        if policy.inFlight { policy.finish(success: false, now: Date()) }
        isLoading = false
        snapshot.isLoadingQuotas = false
        onChange?(snapshot)
    }

    func injectDemo(_ scenario: DemoScenario = .standard) {
        stop()
        policy = ClaudeRefreshPolicy()
        let now = Date()
        func group(_ name: String, _ short: String, _ summary: String?, _ percentages: [Int], timed: Bool) -> ModelQuotaGroup {
            ModelQuotaGroup(name: name, shortName: short, modelsSummary: summary, buckets: [
                ModelQuotaBucket(id: short + "-5h", kind: .fiveHour, rawWindow: "5h", durationMinutes: 300,
                                 remainingPercent: percentages[0], resetsAt: timed ? now.addingTimeInterval(294 * 60) : nil),
                ModelQuotaBucket(id: short + "-weekly", kind: .weekly, rawWindow: "weekly", durationMinutes: 10_080,
                                 remainingPercent: percentages[1], resetsAt: timed ? now.addingTimeInterval(117 * 3600) : nil),
            ])
        }
        var groups = [
            group("Gemini Models", "Gemini", "Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen", [97, 71], timed: true),
            group("Claude and GPT models", "Claude/GPT", "Claude Opus 5.5, Claude Sonnet 5.5", [100, 100], timed: false),
        ]
        if scenario != .standard { groups.append(group("Demo Low models", "Demo Low", "Demo Low Model A, Demo Low Model B", [22, 8], timed: true)) }
        if scenario == .eightBuckets { groups.append(group("Demo Extra models", "Demo Extra", "Demo Extra Model", [64, 48], timed: true)) }
        snapshot = DashboardSnapshot(provider: .antigravity, refreshedAt: now, quotaSource: "演示数据", modelQuotas: groups)
        lastErrorCategory = nil
        onChange?(snapshot)
    }

    private static func failureMessage(_ category: String) -> String {
        switch category {
        case "cli_missing": return "未检测到 agy CLI，请先安装到 ~/.local/bin/agy 后重试。"
        case "unavailable": return "Antigravity 用量暂不可用（使用 Gemini API Key 登录时不支持）。请确认账号后点按重试。"
        case "timeout": return "读取 Antigravity 用量超时，请稍后点按重试。"
        default: return "Antigravity 用量读取失败，请稍后点按重试。"
        }
    }
}
