import CodexTouchBarCore
import Foundation
import TouchBarPrivateBridge

final class CodexActivityMonitor {
    var onTasks: (([TaskSnapshot]) -> Void)?

    // Active Desktop turns are tracked directly via `active_chat_turns` in
    // `sqlite/codex.db`. This window covers CLI turns that only write to logs.
    private let activityWindow: TimeInterval = 75
    private let desktopPostTurnGrace: TimeInterval = 10

    private let queue = DispatchQueue(label: "com.whitney.CodexTouchBar.activity", qos: .utility)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var timer: DispatchSourceTimer?
    private var firstSeen: [String: Date] = [:]
    private var lastKnownTitles: [String: String] = [:]
    private var stopped = false

    init() {
        queue.setSpecific(key: queueKey, value: 1)
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            self.stopped = false
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(200))
            timer.setEventHandler { [weak self] in self?.refresh() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        let cleanup = {
            self.stopped = true
            self.timer?.cancel()
            self.timer = nil
            self.firstSeen.removeAll()
            self.lastKnownTitles.removeAll()
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            cleanup()
        } else {
            queue.sync(execute: cleanup)
        }
    }

    deinit { stop() }

    private func refresh() {
        guard !stopped else { return }
        let rows = CTBReadRecentCodexActivity(activityWindow)
        let now = Date()
        var liveIDs = Set<String>()
        let tasks: [TaskSnapshot] = rows.compactMap { row in
            guard
                let id = row["id"] as? String,
                let updatedSeconds = (row["updatedAt"] as? NSNumber)?.doubleValue
            else { return nil }
            let updatedAt = Date(timeIntervalSince1970: updatedSeconds)
            let isActiveTurn = (row["isActiveTurn"] as? NSNumber)?.boolValue ?? false
            let hasActiveTurnsTable = (row["hasActiveTurnsTable"] as? NSNumber)?.boolValue ?? false
            let source = (row["source"] as? String ?? "").lowercased()
            let isDesktopSource = source == "vscode" || source == "appserver" || source.contains("chatgpt") || source.contains("atlas")

            if !isActiveTurn && hasActiveTurnsTable && isDesktopSource {
                guard now.timeIntervalSince(updatedAt) <= desktopPostTurnGrace else { return nil }
            }

            liveIDs.insert(id)
            let startedAt: Date
            if let authoritativeStart = (row["startedAt"] as? NSNumber)?.doubleValue, authoritativeStart > 0 {
                let candidate = Date(timeIntervalSince1970: authoritativeStart)
                startedAt = min(candidate, now)
                firstSeen[id] = startedAt
            } else {
                let recorded = firstSeen[id] ?? updatedAt
                startedAt = min(recorded, now)
                firstSeen[id] = startedAt
            }

            let workspace = (row["workspace"] as? String).flatMap(Self.nonempty) ?? "Codex"
            let rawTitle = row["rawTitle"] as? String ?? ""
            let explicitName = row["explicitName"] as? String ?? ""
            let resolvedTitle = CodexTaskTitleResolver.resolve(
                catalogTitle: rawTitle,
                explicitName: explicitName,
                existingTitle: lastKnownTitles[id],
                workspaceName: workspace
            )
            if !CodexTaskTitleResolver.isPlaceholder(resolvedTitle) {
                lastKnownTitles[id] = resolvedTitle
            }
            return TaskSnapshot(
                sessionID: id,
                title: resolvedTitle,
                workspaceName: workspace,
                phase: .thinking,
                toolName: nil,
                startedAt: startedAt,
                updatedAt: updatedAt
            )
        }
        firstSeen = firstSeen.filter { liveIDs.contains($0.key) }
        lastKnownTitles = lastKnownTitles.filter { liveIDs.contains($0.key) }
        DispatchQueue.main.async { [weak self] in self?.onTasks?(tasks) }
    }

    static func displayTitle(from rawTitle: String, fallback: String) -> String {
        CodexTaskTitleResolver.cleanTitle(rawTitle) ?? fallback
    }

    private static func nonempty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
