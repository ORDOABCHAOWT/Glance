import CodexTouchBarCore
import Darwin
import Foundation

final class CodexAppServerClient {
    var onQuotas: (([QuotaWindow]) -> Void)?
    var onThreadTitles: (([String: String]) -> Void)?
    var onError: ((String) -> Void)?

    private struct ExecutableIdentity: Equatable {
        let path: String
        let systemNumber: Int
        let fileNumber: UInt64
        let modificationDate: Date?

        static func resolve(url: URL) -> ExecutableIdentity? {
            let resolvedPath = url.resolvingSymlinksInPath().path
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedPath) else {
                return nil
            }
            let sysNum = (attrs[.systemNumber] as? NSNumber)?.intValue ?? 0
            let fileNum = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            let modDate = attrs[.modificationDate] as? Date
            return ExecutableIdentity(
                path: resolvedPath,
                systemNumber: sysNum,
                fileNumber: fileNum,
                modificationDate: modDate
            )
        }
    }

    private enum RequestKind { case initialize, rateLimits, threadList }
    private let queue = DispatchQueue(label: "com.whitney.CodexTouchBar.app-server")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var process: Process?
    private var input: FileHandle?
    private var outputBuffer = Data()
    private var requestKinds: [Int: RequestKind] = [:]
    private var nextRequestID = 1
    private var timer: DispatchSourceTimer?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var connectionID = UUID()
    private var requestDeadlines: [Int: Date] = [:]
    private var lastRefresh = Date.distantPast
    private var nextAllowedLaunch = Date.distantPast
    private var consecutiveFailures = 0
    private var launchedExecutableIdentity: ExecutableIdentity?
    private var isActive = false
    private var wakeWorkItem: DispatchWorkItem?
    private var postTurnWorkItem: DispatchWorkItem?
    private let executableResolver: () -> URL?

    private let foregroundRefreshInterval: TimeInterval = 20
    private let backgroundRefreshInterval: TimeInterval = 60
    private let requestTimeout: TimeInterval = 25

    init(executableResolver: @escaping () -> URL? = CodexExecutableLocator.find) {
        self.executableResolver = executableResolver
        queue.setSpecific(key: queueKey, value: 1)
    }
    private var isInitialized = false
    private var isStopped = false

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isStopped = false
            guard self.timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 3, repeating: 3, leeway: .milliseconds(500))
            timer.setEventHandler { [weak self] in self?.maintainConnection() }
            timer.resume()
            self.timer = timer
            self.launchIfNeeded()
        }
    }

    func stop() {
        let cleanup = {
            self.isStopped = true
            self.wakeWorkItem?.cancel()
            self.wakeWorkItem = nil
            self.postTurnWorkItem?.cancel()
            self.postTurnWorkItem = nil
            self.timer?.cancel()
            self.timer = nil
            self.resetConnection()
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            cleanup()
        } else {
            queue.sync(execute: cleanup)
        }
    }

    deinit { stop() }

    func setActive(_ active: Bool) {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            let becameActive = active && !self.isActive
            self.isActive = active
            guard becameActive else { return }
            if self.replaceProcessIfExecutableChanged() { return }
            if !self.isInitialized {
                self.nextAllowedLaunch = .distantPast
                self.launchIfNeeded()
            } else if self.consecutiveFailures > 0 || Date().timeIntervalSince(self.lastRefresh) >= 8 {
                self.refresh()
            }
        }
    }

    func notifyActivityChanged(turnEnded: Bool) {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.triggerThrottledRefresh(minInterval: 6)
            guard turnEnded else { return }
            self.postTurnWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.isStopped else { return }
                self.triggerThrottledRefresh(minInterval: 2)
            }
            self.postTurnWorkItem = item
            self.queue.asyncAfter(deadline: .now() + 2.5, execute: item)
        }
    }

    func handleWake() {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.wakeWorkItem?.cancel()
            // Drop any pre-sleep app-server process immediately so it does not
            // stall on half-open sockets while Wi-Fi / system proxy wakes up.
            self.resetConnection()
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.isStopped else { return }
                self.nextAllowedLaunch = .distantPast
                self.launchIfNeeded()
            }
            self.wakeWorkItem = item
            self.queue.asyncAfter(deadline: .now() + 3, execute: item)
        }
    }

    func requestRefresh() {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.nextAllowedLaunch = .distantPast
            if self.replaceProcessIfExecutableChanged() { return }
            if self.consecutiveFailures > 0 && self.process?.isRunning == true {
                self.resetConnection()
                self.launchIfNeeded()
            } else if self.isInitialized {
                self.refresh(force: true)
            } else {
                self.launchIfNeeded()
            }
        }
    }

    private func triggerThrottledRefresh(minInterval: TimeInterval) {
        if replaceProcessIfExecutableChanged() { return }
        if !isInitialized {
            launchIfNeeded()
        } else if Date().timeIntervalSince(lastRefresh) >= minInterval {
            refresh()
        }
    }

    @discardableResult
    private func replaceProcessIfExecutableChanged() -> Bool {
        guard process?.isRunning == true,
              let launched = launchedExecutableIdentity,
              let currentURL = executableResolver(),
              let current = ExecutableIdentity.resolve(url: currentURL),
              current != launched else {
            return false
        }
        resetConnection()
        nextAllowedLaunch = .distantPast
        launchIfNeeded()
        return true
    }

    private func resetConnection() {
        connectionID = UUID()
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        stdoutHandle = nil
        stderrHandle = nil
        try? input?.close()
        input = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        launchedExecutableIdentity = nil
        isInitialized = false
        outputBuffer.removeAll()
        requestKinds.removeAll()
        requestDeadlines.removeAll()
    }

    private func scheduleReconnectAfterFailure() {
        consecutiveFailures += 1
        let delay = min(30.0, 2.0 * pow(2.0, Double(max(0, min(4, consecutiveFailures - 1)))))
        nextAllowedLaunch = Date().addingTimeInterval(delay)
        resetConnection()
    }

    private func maintainConnection() {
        guard !isStopped else { return }
        if replaceProcessIfExecutableChanged() { return }
        let now = Date()
        if requestDeadlines.values.contains(where: { $0 < now }) {
            emitError("Codex 数据连接超时，正在重连")
            scheduleReconnectAfterFailure()
        }
        if process?.isRunning != true {
            guard now >= nextAllowedLaunch else { return }
            launchIfNeeded()
            return
        }
        guard isInitialized else { return }
        let interval: TimeInterval
        if consecutiveFailures > 0 {
            interval = min(45.0, 5.0 * pow(2.0, Double(min(3, consecutiveFailures - 1))))
        } else {
            interval = isActive ? foregroundRefreshInterval : backgroundRefreshInterval
        }
        if now.timeIntervalSince(lastRefresh) >= interval {
            refresh()
        }
    }

    private func launchIfNeeded() {
        guard !isStopped, process?.isRunning != true, Date() >= nextAllowedLaunch else { return }
        resetConnection()
        guard let executable = executableResolver() else {
            emitError("找不到 Codex App Server")
            return
        }
        let executableIdentity = ExecutableIdentity.resolve(url: executable)

        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = executable
        process.arguments = ["app-server", "--stdio"]
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let generation = connectionID
        process.terminationHandler = { [weak self] _ in
            self?.queue.async {
                guard let self, self.connectionID == generation, !self.isStopped else { return }
                self.scheduleReconnectAfterFailure()
                self.emitError("Codex 数据连接已断开，正在重连")
            }
        }
        stdoutHandle = stdoutPipe.fileHandleForReading
        stderrHandle = stderrPipe.fileHandleForReading
        stdoutHandle?.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.queue.async {
                guard let self, self.connectionID == generation else { return }
                self.consume(data)
            }
        }
        stderrHandle?.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }

        do {
            try process.run()
            self.process = process
            self.launchedExecutableIdentity = executableIdentity
            input = stdinPipe.fileHandleForWriting
            isInitialized = false
            sendInitialize()
        } catch {
            scheduleReconnectAfterFailure()
            emitError("无法启动 Codex App Server，正在重试")
        }
    }

    private func sendInitialize() {
        let id = allocate(.initialize)
        send([
            "method": "initialize",
            "id": id,
            "params": [
                "clientInfo": [
                    "name": "codex_touch_bar",
                    "title": "Codex Touch Bar",
                    "version": "0.1.0",
                ],
                "capabilities": [
                    "experimentalApi": false,
                    "optOutNotificationMethods": [
                        "item/agentMessage/delta",
                        "item/reasoning/textDelta",
                        "item/commandExecution/outputDelta",
                    ],
                ],
            ],
        ])
    }

    private func beginPolling() {
        guard !isInitialized else { return }
        isInitialized = true
        refresh()

    }

    private func refresh(force: Bool = false) {
        if !force && requestKinds.values.contains(where: { $0 == .rateLimits }) { return }
        lastRefresh = Date()
        if !requestKinds.values.contains(where: { $0 == .rateLimits }) {
            let rateID = allocate(.rateLimits)
            send(["method": "account/rateLimits/read", "id": rateID, "params": [:]])
        }
        if !requestKinds.values.contains(where: { $0 == .threadList }) {
            let listID = allocate(.threadList)
            send([
                "method": "thread/list",
                "id": listID,
                "params": [
                    "limit": 100,
                    "sortKey": "updated_at",
                    "sortDirection": "desc",
                    "archived": false,
                    "useStateDbOnly": true,
                    "sourceKinds": ["appServer", "cli", "vscode", "exec"],
                ],
            ])
        }
    }

    private func consume(_ data: Data) {
        outputBuffer.append(data)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer.prefix(upTo: newline)
            outputBuffer.removeSubrange(...newline)
            guard
                !line.isEmpty,
                let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
            else { continue }
            handle(object)
        }
    }

    private func handle(_ object: [String: Any]) {
        if let notification = RateLimitParser.parseUpdatedNotification(object) {
            consecutiveFailures = 0
            emitQuotas(notification.windows)
            return
        }
        if object["method"] as? String == "thread/name/updated",
           let params = object["params"] as? [String: Any],
           let threadID = params["threadId"] as? String,
           let rawName = (params["threadName"] as? String ?? params["name"] as? String),
           let clean = CodexTaskTitleResolver.cleanTitle(rawName) {
            emitThreadTitles([threadID: clean])
            return
        }
        guard let id = (object["id"] as? NSNumber)?.intValue ?? object["id"] as? Int else { return }
        guard let kind = requestKinds.removeValue(forKey: id) else { return }
        requestDeadlines.removeValue(forKey: id)
        if let error = object["error"] as? [String: Any] {
            let rawMessage = error["message"] as? String ?? ""
            if kind == .initialize || kind == .rateLimits {
                emitError(Self.userFacingErrorMessage(from: rawMessage))
            }
            if kind == .initialize {
                scheduleReconnectAfterFailure()
            } else if kind == .rateLimits {
                if Self.shouldResetConnection(forErrorMessage: rawMessage) || consecutiveFailures >= 1 {
                    scheduleReconnectAfterFailure()
                } else {
                    consecutiveFailures += 1
                }
            }
            return
        }
        switch kind {
        case .initialize:
            send(["method": "initialized", "params": [:]])
            beginPolling()
        case .rateLimits:
            do {
                let windows = try RateLimitParser.parseResponse(object).windows
                consecutiveFailures = 0
                emitQuotas(windows)
            } catch {
                consecutiveFailures += 1
                emitError("暂时无法读取 Codex 额度，正在重试")
                if consecutiveFailures >= 2 {
                    scheduleReconnectAfterFailure()
                }
            }
        case .threadList:
            emitThreadTitles(parseThreadTitles(object))
        }
    }

    static func shouldResetConnection(forErrorMessage rawMessage: String) -> Bool {
        let lower = rawMessage.lowercased()
        let triggers = [
            "failed to load configuration",
            "timed out",
            "timeout",
            "connection",
            "closed",
            "sign-in",
            "unauthorized",
            "shutting down",
        ]
        return triggers.contains { lower.contains($0) }
    }

    static func userFacingErrorMessage(from rawMessage: String) -> String {
        let lower = rawMessage.lowercased()
        if lower.contains("timed out") || lower.contains("timeout") {
            return "Codex 配置或网络请求超时，正在自动重连"
        }
        if lower.contains("failed to load configuration") {
            return "Codex 配置加载失败，正在自动重连"
        }
        if lower.contains("sign-in") || lower.contains("unauthorized") || lower.contains("auth") {
            return "Codex 登录状态暂不可用，正在重试"
        }
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed.range(of: #"[\u4e00-\u9fff]"#, options: .regularExpression) != nil {
            return trimmed
        }
        return "Codex 额度暂时无法更新，正在自动重试"
    }

    private func parseThreadTitles(_ object: [String: Any]) -> [String: String] {
        guard
            let result = object["result"] as? [String: Any],
            let data = result["data"] as? [[String: Any]]
        else { return [:] }
        var titles: [String: String] = [:]
        for thread in data {
            guard let id = thread["id"] as? String else { continue }
            // title, preview, and firstUserMessage can all be derived from
            // request body content. Only an explicit thread name is safe to
            // use as a Touch Bar project label.
            guard let rawTitle = thread["name"] as? String,
                  let clean = CodexTaskTitleResolver.cleanTitle(rawTitle) else { continue }
            titles[id] = clean
        }
        return titles
    }

    private func allocate(_ kind: RequestKind) -> Int {
        defer { nextRequestID += 1 }
        requestKinds[nextRequestID] = kind
        requestDeadlines[nextRequestID] = Date().addingTimeInterval(requestTimeout)
        return nextRequestID
    }

    private func send(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object), let input else { return }
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        do { try input.write(contentsOf: data) }
        catch {
            emitError("Codex 数据连接已断开，正在重连")
            resetConnection()
        }
    }

    private func emitQuotas(_ windows: [QuotaWindow]) {
        DispatchQueue.main.async { [weak self] in self?.onQuotas?(windows) }
    }

    private func emitThreadTitles(_ titles: [String: String]) {
        DispatchQueue.main.async { [weak self] in self?.onThreadTitles?(titles) }
    }

    private func emitError(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onError?(message) }
    }

}
