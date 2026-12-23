import CodexTouchBarCore
import Foundation

private enum CheckFailure: Error, CustomStringConvertible {
    case failed(String)
    var description: String {
        switch self { case .failed(let message): return message }
    }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw CheckFailure.failed(message) }
}

private func checkHookAllowlist() throws {
    let json: [String: Any] = [
        "session_id": "thr_secret",
        "turn_id": "turn_1",
        "hook_event_name": "PreToolUse",
        "cwd": "/Users/whitney/Secret Project",
        "tool_name": "mcp__server__browser",
        "transcript_path": "/secret/full/transcript.jsonl",
        "tool_input": ["command": "cat ~/.ssh/id_ed25519"],
        "tool_response": "private output",
        "model": "private-model",
        "permission_mode": "bypassPermissions",
    ]
    let data = try JSONSerialization.data(withJSONObject: json)
    let packet = try HookPacketParser.parse(data: data, now: Date(timeIntervalSince1970: 10))
    try expect(packet.workspaceName == "Secret Project", "workspace basename was not sanitized")
    try expect(packet.toolName == "browser", "tool display name was not sanitized")

    let text = String(decoding: try JSONEncoder().encode(packet), as: UTF8.self)
    for forbidden in ["transcript", "id_ed25519", "/Users/whitney", "private-model", "private output"] {
        try expect(!text.contains(forbidden), "sensitive field leaked into HookPacket: \(forbidden)")
    }
    try expect(packet.phase == .usingTool, "PreToolUse phase mapping failed")
}

private func checkRateLimits() throws {
    let response: [String: Any] = [
        "id": 2,
        "result": [
            "rateLimitsByLimitId": [
                "codex": [
                    "primary": ["usedPercent": 27, "windowDurationMins": 300, "resetsAt": 2_000_000_000],
                    "secondary": ["usedPercent": 61, "windowDurationMins": 10_080, "resetsAt": 2_000_100_000],
                ]
            ]
        ]
    ]
    let windows = try RateLimitParser.parseResponse(response).windows
    try expect(windows.map(\.kind) == [.fiveHour, .weekly], "quota windows were classified incorrectly")
    try expect(windows.map(\.remainingPercent) == [73, 39], "remaining quota calculation failed")

    let clamped: [String: Any] = [
        "result": ["rateLimits": ["primary": ["usedPercent": 140, "windowDurationMins": 300]]]
    ]
    let clampedWindow = try RateLimitParser.parseResponse(clamped).windows.first
    try expect(clampedWindow?.remainingPercent == 0, "quota clamp failed")
}

private func checkClaudeUsage() throws {
    let object: [String: Any] = [
        "version": 2,
        "samples": [["t": Date().timeIntervalSince1970 * 1000, "org": "opaque", "u": ["fh": 31, "sd": 68]]]
    ]
    let windows = try ClaudeUsageParser.parsePlanUsage(object)
    try expect(windows.map(\.kind) == [.fiveHour, .weekly], "Claude usage windows were not classified")
    try expect(windows.map(\.remainingPercent) == [69, 32], "Claude remaining usage was calculated incorrectly")
    do {
        _ = try ClaudeUsageParser.parsePlanUsage(["version": 2, "samples": [["t": Date().timeIntervalSince1970 * 1000, "org": "opaque", "u": ["fh": 140, "sd": 0]]]])
        throw CheckFailure.failed("invalid Claude percent was accepted")
    } catch ClaudeUsageParser.ParseError.missingUsage { }
    let oauth = try ClaudeUsageParser.parseOAuthUsage(["five_hour": ["utilization": 1], "seven_day": ["utilization": 0.5]])
    try expect(oauth.map(\.usedPercent) == [1, 1], "OAuth utilization percentages were scaled incorrectly")
}

private func checkClaudeInvalidDataAndTimes() throws {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    func history(_ value: Any, time: Double? = nil, version: Any = 2) -> [String: Any] {
        ["version": version, "samples": [["t": time ?? now.timeIntervalSince1970 * 1000, "org": "test-org", "u": ["fh": value, "sd": 20]]]]
    }
    func rejects(_ message: String, _ action: () throws -> Void) throws {
        do { try action() }
        catch is ClaudeUsageParser.ParseError { return }
        throw CheckFailure.failed(message)
    }
    for value: Any in [true, "12", -0.1, 100.1, Double.nan, Double.infinity] {
        try rejects("invalid history utilization accepted: \(value)") { _ = try ClaudeUsageParser.parseHistory(history(value), now: now) }
        try rejects("invalid OAuth utilization accepted: \(value)") { _ = try ClaudeUsageParser.parseOAuthUsage(["five_hour": ["utilization": value]]) }
    }
    for version: Any in [true, "2", 2.9, 1, Double.nan] {
        try rejects("invalid history version accepted") { _ = try ClaudeUsageParser.parseHistory(history(10, version: version), now: now) }
    }
    for time in [0, -1, Double.infinity, Double.nan, now.addingTimeInterval(301).timeIntervalSince1970 * 1000] {
        try rejects("invalid sample timestamp accepted") { _ = try ClaudeUsageParser.parseHistory(history(10, time: time), now: now) }
    }
    let old = ["t": now.addingTimeInterval(-3600).timeIntervalSince1970 * 1000, "org": "old", "u": ["fh": 80, "sd": 90]] as [String: Any]
    let recent = ["t": now.addingTimeInterval(-60).timeIntervalSince1970 * 1000, "org": "recent", "u": ["fh": 25, "sd": 35]] as [String: Any]
    let parsed = try ClaudeUsageParser.parseHistory(["version": 2, "samples": [recent, old]], now: now)
    try expect(parsed.organization == "recent" && parsed.sampledAt == now.addingTimeInterval(-60), "history must select actual latest sample, independent of array order")
    try expect(parsed.windows.map(\.remainingPercent) == [75, 65] && parsed.windows.allSatisfy { $0.resetsAt == nil }, "history must retain percentages and never invent reset times")
    let oauth = try ClaudeUsageParser.parseOAuthUsage([
        "five_hour": ["utilization": 0.5, "resets_at": "2033-05-18T03:33:20.250Z"],
        "seven_day": ["utilization": 100, "resets_at": "2033-05-18T03:33:20Z"]
    ])
    try expect(oauth.map(\.usedPercent) == [1, 100] && oauth.allSatisfy { $0.resetsAt != nil }, "OAuth percentages or fractional/plain ISO reset parsing failed")
    try rejects("unverified OAuth aliases accepted") { _ = try ClaudeUsageParser.parseOAuthUsage(["five_hour": ["usedPercent": 20]]) }
}

private func checkRefreshPolicy() throws {
    var policy = ClaudeRefreshPolicy()
    let t = Date(timeIntervalSince1970: 1_000)
    try expect(policy.begin(.foreground, now: t), "initial foreground refresh should start")
    try expect(!policy.begin(.foreground, now: t.addingTimeInterval(1)), "in-flight refresh was duplicated")
    policy.finish(success: false, now: t.addingTimeInterval(2))
    try expect(!policy.begin(.foreground, now: t.addingTimeInterval(31)), "failure backoff was ignored")
    try expect(policy.begin(.manual, now: t.addingTimeInterval(31)), "manual refresh did not bypass delay")
    policy.finish(success: true, now: t.addingTimeInterval(32))
    try expect(!policy.begin(.foreground, now: t.addingTimeInterval(60)), "foreground refresh ignored 30 second cadence")
    try expect(policy.begin(.periodic, now: t.addingTimeInterval(93)), "periodic refresh cadence failed")
    policy.finish(success: true, now: t.addingTimeInterval(94))
    try expect(!policy.begin(.periodic, now: t.addingTimeInterval(152)), "periodic refresh started before 60 seconds")
    try expect(policy.begin(.periodic, now: t.addingTimeInterval(153)), "periodic refresh failed at 60 seconds")
    policy.finish(success: true, now: t.addingTimeInterval(154))
    try expect(policy.begin(.foreground, now: t.addingTimeInterval(183)), "foreground refresh failed at 30 seconds")
    policy.finish(success: true, now: t.addingTimeInterval(184))
    for index in 1...8 {
        let attempt = t.addingTimeInterval(Double(200 + index))
        try expect(policy.begin(.manual, now: attempt), "manual attempt was unexpectedly blocked")
        policy.finish(success: false, now: attempt)
        let expected = min(900, 60 * pow(2, Double(index - 1)))
        try expect(policy.failureDeadline == attempt.addingTimeInterval(expected), "exponential backoff or cap failed")
    }
    try expect(!policy.begin(.foreground, now: t.addingTimeInterval(1000)), "backoff cap not enforced")
    try expect(policy.begin(.manual, now: t.addingTimeInterval(1000)), "manual could not bypass backoff")
    try expect(!policy.begin(.manual, now: t.addingTimeInterval(1001)), "manual duplicated an in-flight request")
    policy.finish(success: true, now: t.addingTimeInterval(1002))
    try expect(policy.failures == 0 && policy.lastSuccess == t.addingTimeInterval(1002), "successful refresh did not reset failures")
}

private func checkClaudeTaskStatuses() throws {
    let cases: [(String?, TaskPhase?)] = [("working", .thinking), ("running", .thinking), ("Using the browser", .usingTool), ("Awaiting input", .waitingInput), ("Approval required", .waitingApproval), ("idle", nil), ("Done", nil), ("completed", nil), ("unknown", nil), (nil, nil)]
    for (raw, expected) in cases { try expect(ClaudeTaskStatus.phase(for: raw) == expected, "Claude status mapping failed for \(raw ?? "nil")") }
    try expect(ClaudeTaskStatus.phase(forRowLabel: "Running 清理 Claude 缓存和文件", title: "清理 Claude 缓存和文件") == .thinking, "running row label was missed")
    try expect(ClaudeTaskStatus.phase(forRowLabel: "Idle 清理 Claude 缓存和文件", title: "清理 Claude 缓存和文件") == nil, "idle row was included")
    try expect(ClaudeTaskStatus.phase(forRowLabel: "Awaiting answer Email unsubscribe automation", title: "Email unsubscribe automation") == .waitingInput, "Cowork awaiting-answer row was missed")
    try expect(ClaudeTaskStatus.activeRow("Running 清理 Claude 缓存和文件")?.title == "清理 Claude 缓存和文件", "active row title was missed")
    try expect(ClaudeTaskStatus.activeRow("Idle 清理 Claude 缓存和文件") == nil, "idle row was misread as active")
    try expect(ClaudeTaskStatus.phase(forRowLabel: "Running another task", title: "清理 Claude 缓存和文件") == nil, "row status crossed titles")
}

private func checkClaudeSessionRegistry() throws {
    let hostID = "local_31d5ae3e-0bcc-4184-857a-b1b797259fe5"
    func registration(_ overrides: [String: Any?]) -> Data {
        var object: [String: Any] = [
            "pid": 73915,
            "sessionId": "da911531-5409-4717-a737-c10a798bbe54",
            "cwd": "/Users/whitney/Secret Project",
            "messagingSocketPath": "/private/tmp/secret.sock",
            "kind": "interactive",
            "entrypoint": "claude-desktop",
            "hostSessionId": hostID,
            "name": "日语学习应用 UI/交互优化",
            "status": "busy",
            "statusUpdatedAt": 1_790_405_336_222,
            "procStart": "Sat Sep 26 06:48:54 2026",
        ]
        for (key, value) in overrides { object[key] = value }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    let busy = ClaudeSessionRegistry.parse(registration([:]))
    try expect(busy?.pid == 73915 && busy?.hostSessionID == hostID, "desktop registration was not decoded")
    try expect(busy?.title == "日语学习应用 UI/交互优化", "registry title was not kept")
    try expect(busy?.phase == .thinking, "busy registry status must count as running")
    try expect(busy?.statusChangedAt == Date(timeIntervalSince1970: 1_790_405_336.222), "status time was not read as milliseconds")
    try expect(busy?.processStartedAt == Date(timeIntervalSince1970: 1_790_405_334), "procStart was not read as UTC")
    try expect(ClaudeSessionRegistry.parse(registration(["procStart": "Sat Sep  6 06:48:54 2026"]))?.processStartedAt != nil, "space-padded procStart was rejected")

    let phases: [(String?, String?, TaskPhase?)] = [
        ("busy", nil, .thinking), ("shell", nil, .usingTool),
        ("waiting", "permission prompt", .waitingApproval), ("waiting", "sandbox request", .waitingApproval),
        ("waiting", "input needed", .waitingInput), ("waiting", "dialog open", .waitingInput), ("waiting", nil, .waitingInput),
        ("idle", nil, nil), ("running", nil, nil), (nil, nil, nil),
    ]
    for (status, waitingFor, expected) in phases {
        try expect(ClaudeSessionRegistry.phase(status: status, waitingFor: waitingFor) == expected, "registry phase failed for \(status ?? "nil")/\(waitingFor ?? "nil")")
    }

    let rejected: [(String, [String: Any?])] = [
        ("CLI session", ["entrypoint": "cli"]),
        ("background session", ["kind": "bg"]),
        ("missing desktop ID", ["hostSessionId": nil]),
        ("malformed desktop ID", ["hostSessionId": "local_../../x"]),
        ("cloud session ID", ["hostSessionId": "session_abc"]),
        ("boolean pid", ["pid": true]),
        ("fractional pid", ["pid": 12.5]),
        ("negative pid", ["pid": -4]),
        ("string pid", ["pid": "73915"]),
    ]
    for (label, overrides) in rejected {
        try expect(ClaudeSessionRegistry.parse(registration(overrides)) == nil, "registry accepted \(label)")
    }
    try expect(ClaudeSessionRegistry.parse(Data("not json".utf8)) == nil, "registry accepted invalid JSON")
    try expect(ClaudeSessionRegistry.parse(Data(repeating: 0x20, count: ClaudeSessionRegistry.maximumFileSize + 1)) == nil, "registry accepted an oversized file")

    for name in ["line 1\nline 2", "  ", String(repeating: "长", count: 161)] {
        let record = ClaudeSessionRegistry.parse(registration(["name": name]))
        try expect(record != nil && record?.title == nil, "unsafe registry title was kept")
    }
    try expect(ClaudeSessionRegistry.parse(registration(["status": "idle"]))?.phase == nil, "idle session was shown as active")

    let link = ClaudeSessionRegistry.deepLink(forDesktopSession: hostID)?.absoluteString
    try expect(link == "claude://code/continue?session=\(hostID)", "Claude Desktop session link is wrong: \(link ?? "nil")")
    try expect(ClaudeSessionRegistry.deepLink(forDesktopSession: "local_x?session=last") == nil, "malformed session link was built")
}

private func agData(_ groups: [Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["status": "SUCCESS", "command": ["name": "usage", "data": ["groups": groups]]])
}
private func agBucket(_ fraction: Any = 0.97, window: String = "5h", reset: String = "2026-12-08T19:09:06Z", id: Any = "bucket") -> [String: Any] {
    ["remaining_fraction": fraction, "window": window, "reset_time": reset, "id": id]
}
private func agGroup(_ name: Any = "Gemini Models", buckets: Any = [agBucket()]) -> [String: Any] {
    ["name": name, "description": "Models within this group: Example", "buckets": buckets]
}
private func agFixture() throws -> [ModelQuotaGroup] {
    try AntigravityUsageParser.parse(agData([
        agGroup(buckets: [agBucket(0.7133712768554688, window: "weekly", reset: "2026-12-13T12:10:40Z", id: "gemini-week"), agBucket(0.9672363996505737, id: "gemini-5h")]),
        agGroup("Claude and GPT models", buckets: [agBucket(1, window: "weekly", reset: "1970-01-01T00:00:00Z", id: "3p-week"), agBucket(1, reset: "1970-01-01T00:00:00Z", id: "3p-5h")])
    ]))
}
private func checkAntigravityUsageParsing() throws {
    let groups = try agFixture()
    try expect(groups.map(\.shortName) == ["Gemini", "Claude/GPT"], "AG short names")
    try expect(groups.map { $0.buckets.map(\.remainingPercent) } == [[97, 71], [100, 100]], "AG percentages")
    try expect(groups.allSatisfy { $0.buckets.map(\.kind) == [.fiveHour, .weekly] }, "AG bucket order")
    let iso = ISO8601DateFormatter()
    try expect(groups[0].buckets.map(\.resetsAt) == [iso.date(from: "2026-12-08T19:09:06Z"), iso.date(from: "2026-12-13T12:10:40Z")], "AG resets")
    try expect(groups[1].buckets.allSatisfy { $0.resetsAt == nil }, "AG epoch")
    try expect(groups[0].modelsSummary == "Example", "AG tooltip summary")
    let summary = AntigravityUsageFormatter.diagnosticSummary(groups)
    try expect(summary == "g1.fiveHour=97% g1.weekly=71% g2.fiveHour=100% g2.weekly=100%", "AG diagnostic shape")
    for forbidden in ["Gemini", "Claude", "GPT", "gemini", "3p"] { try expect(!summary.contains(forbidden), "AG diagnostic privacy") }
    try expect(DashboardSnapshot(provider: .antigravity, modelQuotas: groups).modelQuotas == groups, "AG snapshot")
    try expect(DashboardSnapshot().modelQuotas.isEmpty && !DashboardSnapshot().isLoadingQuotas, "AG snapshot defaults")
    let bucket = ModelQuotaBucket(id: "x", kind: .other, rawWindow: nil, durationMinutes: nil, remainingPercent: -8, resetsAt: nil)
    try expect(bucket.remainingPercent == 0, "AG model clamp")
}
private func checkAntigravityInvalidData() throws {
    func fails(_ data: Data, _ error: AntigravityUsageParser.ParseError) throws {
        do { _ = try AntigravityUsageParser.parse(data); throw CheckFailure.failed("AG invalid accepted") }
        catch let actual as AntigravityUsageParser.ParseError { try expect(actual == error, "AG wrong parse error") }
    }
    for text in ["not JSON", "[]", "{\"status\":\"SUCCESS\",\"command\":{\"name\":\"other\",\"data\":{\"groups\":[]}}}", "{\"status\":\"SUCCESS\",\"command\":{\"name\":\"usage\",\"data\":{\"groups\":{}}}}"] {
        try fails(Data(text.utf8), .invalidResponse)
    }
    try fails(Data(repeating: 32, count: AntigravityUsageParser.maximumInputSize + 1), .invalidResponse)
    try fails(Data("{\"status\":\"ERROR\"}".utf8), .unavailable)
    try fails(agData([]), .missingUsage)
    for value: Any in [true, "0.5", 1.7, -0.2, NSNull()] { try fails(agData([agGroup(buckets: [agBucket(value)])]), .missingUsage) }
    try fails(Data("{\"status\":\"SUCCESS\",\"command\":{\"name\":\"usage\",\"data\":{\"groups\":[{\"name\":\"x\",\"buckets\":[{\"remaining_fraction\":NaN}]}]}}}".utf8), .invalidResponse)
    try fails(agData([agGroup(123), agGroup(" \n\t"), agGroup(buckets: "bad"), agGroup(buckets: [["window": "5h"]])]), .missingUsage)
    let groups = try AntigravityUsageParser.parse(agData([agGroup(" \n" + String(repeating: "长", count: 70) + "\r", buckets: [agBucket(1.0000005, window: String(repeating: "x", count: 40), reset: "2026-12-08T19:09:06.500Z", id: String(repeating: "i", count: 65)), agBucket(-0.0000005, window: "unknown", reset: "bad", id: 5)])]))
    try expect(groups[0].name.count == 60 && !groups[0].name.contains("\n"), "AG clean name")
    let buckets = groups[0].buckets
    try expect(buckets.map(\.remainingPercent) == [100, 0] && buckets.allSatisfy { $0.kind == .other && $0.durationMinutes == nil }, "AG tolerance and unknown")
    try expect(buckets[0].rawWindow?.count == 32 && buckets[0].resetsAt != nil && buckets[1].resetsAt == nil, "AG fractional reset and raw window")
    try expect(buckets.map(\.id) == ["g0-0", "g0-1"], "AG fallback IDs")
    let mixed = try AntigravityUsageParser.parse(agData([agGroup("models", buckets: [
        agBucket(0.5, window: "second", reset: "1969-12-31T23:59:59Z", id: String(repeating: "i", count: 64)),
        agBucket(0.5, window: "weekly"), agBucket(0.5, window: "first"), agBucket(0.5)
    ])]))
    try expect(mixed[0].shortName == "models" && mixed[0].buckets.map(\.kind) == [.fiveHour, .weekly, .other, .other], "AG empty short fallback/order")
    try expect(mixed[0].buckets[2].rawWindow == "second" && mixed[0].buckets[3].rawWindow == "first" && mixed[0].buckets[2].resetsAt == nil && mixed[0].buckets[2].id.count == 64, "AG stable other order/negative reset/64 ID")
    let six = try AntigravityUsageParser.parse(agData((0..<3).map { agGroup("Group \($0)", buckets: [agBucket(), agBucket(window: "weekly")]) }))
    try expect(six.count == 3 && six.flatMap(\.buckets).count == 6, "AG six buckets")
}
private func checkProviderBundleMap() throws {
    for (provider, ids) in TaskProvider.bundleIdentifiers { for id in ids { try expect(TaskProvider.from(bundleIdentifier: id) == provider, "provider bundle map") } }
    try expect(TaskProvider.bundleIdentifiers.values.reduce(0) { $0 + $1.count } == 5, "provider five bundle IDs")
    try expect(TaskProvider.from(bundleIdentifier: nil) == nil && TaskProvider.from(bundleIdentifier: "unknown") == nil, "provider unknown")
    try expect(TaskProvider.allCases.map(\.displayName) == ["Codex", "Claude", "Antigravity"], "provider names")
    let paths = ["/home/test/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
    for i in paths.indices {
        precondition(AntigravityExecutableLocator.find(homeDirectory: "/home/test", isExecutable: { paths[i...].contains($0) })?.path == paths[i])
    }
    precondition(AntigravityExecutableLocator.find(homeDirectory: "/home/test", isExecutable: { _ in false }) == nil)
}
private func checkAntigravityFormatting() throws {
    let groups = try agFixture()
    let now = ISO8601DateFormatter().date(from: "2026-12-08T14:15:06Z")!
    var cadence = ClaudeRefreshPolicy(antigravity: true)
    try expect(cadence.begin(.foreground, now: now), "AG first fetch")
    try expect(!cadence.begin(.manual, now: now), "AG no overlap")
    cadence.finish(success: true, now: now.addingTimeInterval(11))
    try expect(!cadence.begin(.foreground, now: now.addingTimeInterval(12)), "AG fresh result")
    try expect(cadence.begin(.periodic, now: now.addingTimeInterval(25)), "AG periodic")
    cadence.finish(success: false, now: now.addingTimeInterval(27))
    try expect(!cadence.begin(.periodic, now: now.addingTimeInterval(50)), "AG backoff")
    try expect(cadence.begin(.foreground, now: now.addingTimeInterval(55)), "AG retry")
    let paired = AntigravityUsageFormatter.layout(for: groups, now: now, stale: false)
    try expect(paired.mode == .perGroup && paired.blocks.count == 2 && paired.blocks[0].accessibilityText.contains("本周剩余 71%"), "AG paired")
    // Mixed windows still use the individual bucket layout.
    let split = [groups[0]] + groups[1].buckets.map {
        ModelQuotaGroup(name: groups[1].name, shortName: groups[1].shortName, modelsSummary: nil, buckets: [$0])
    }
    let plan = AntigravityUsageFormatter.layout(for: split, now: now, stale: false)
    try expect(plan.mode == .perBucket && plan.blocks.count == 4 && plan.hiddenGroupCount == 0, "AG bucket mode")
    try expect(plan.blocks[0].candidates == ["Gemini 5h 97% ↻4h54", "Gemini 5h 97%", "5h 97%"], "AG B1 B2 B4")
    try expect(plan.blocks[1].candidates.first == "Gemini 周 71% ↻4天21h", "AG weekly countdown")
    try expect(plan.blocks[2].candidates == ["Claude/GPT 5h 100%", "Claude/G 5h 100%", "5h 100%"], "AG B2 B3 B4")
    try expect(plan.blocks.map(\.isGroupEnd) == [false, true, true, true] && plan.blocks.map(\.bucketIndex) == [0, 1, 0, 0], "AG group boundaries")
    try expect(plan.blocks[0].accessibilityText == "Gemini Models，5小时剩余 97%，约 4 小时 54 分钟后重置，点按刷新", "AG accessibility")
    try expect(plan.blocks[2].accessibilityText.contains("尚未开始计时"), "AG no reset accessibility")
    let stale = AntigravityUsageFormatter.layout(for: groups, now: now, stale: true)
    try expect(stale.blocks.allSatisfy { $0.candidates.allSatisfy { $0.hasSuffix("·旧") } && $0.accessibilityText.hasSuffix("，旧数据") && !$0.accessibilityText.contains("↻") && !$0.accessibilityText.contains("·旧") }, "AG stale")
    for (seconds, expected) in [(3240.0, "54分"), (17640, "4h54"), (421200, "4天21h")] {
        try expect(AntigravityUsageFormatter.countdown(until: now.addingTimeInterval(seconds), now: now) == expected, "AG countdown")
    }
    try expect(AntigravityUsageFormatter.countdown(until: now, now: now) == nil, "AG elapsed reset")
    try expect(AntigravityUsageFormatter.shortAbbreviation(for: "Claude/GPT", allShortNames: ["Claude/GPT", "Claude Other"]) == "Claude/G", "AG abbreviation conflict")
    try expect(AntigravityUsageFormatter.shortAbbreviation(for: "LongerThanEight", allShortNames: ["LongerThanEight"]) == "LongerTh", "AG abbreviation limit")
    let seven = groups + [ModelQuotaGroup(name: "Extra", shortName: "Extra", modelsSummary: nil, buckets: [groups[0].buckets[0], groups[0].buckets[0], groups[0].buckets[0]])]
    let combined = AntigravityUsageFormatter.layout(for: seven, now: now, stale: false)
    try expect(combined.mode == .perGroup && combined.blocks.count == 3 && combined.blocks.allSatisfy { $0.bucketIndex == nil }, "AG seven bucket mode")
    try expect(combined.blocks[1].candidates == ["Claude/GPT · 5h 100% · 周 100%", "Claude/GPT 5h 100% 周 100%", "Claude 5h 100% 周 100%", "5h 100% 周 100%", "5h 100 周 100"], "AG G1 G5")
    let many = Array(repeating: groups[0], count: 8)
    let hidden = AntigravityUsageFormatter.layout(for: many, now: now, stale: true)
    try expect(hidden.blocks.count == 6 && hidden.hiddenGroupCount == 2, "AG hidden groups")
    for (percent, expected): (Int, AntigravityAccentLevel) in [(24, .low), (25, .fiveHour), (9, .critical), (10, .low)] {
        let bucket = ModelQuotaBucket(id: "x", kind: .fiveHour, rawWindow: nil, durationMinutes: 300, remainingPercent: percent, resetsAt: nil)
        let group = ModelQuotaGroup(name: "x", shortName: "x", modelsSummary: nil, buckets: [bucket])
        let layout = AntigravityUsageFormatter.layout(for: [group], now: now, stale: false)
        try expect(layout.blocks[0].level == expected && layout.blocks[0].candidates.allSatisfy { !$0.contains("↻") }, "AG threshold/no reset")
        try expect(AntigravityUsageFormatter.layout(for: Array(repeating: group, count: 7), now: now, stale: false).blocks[0].level == expected, "AG group threshold")
    }
    let six = groups + [groups[0]]
    try expect(AntigravityUsageFormatter.layout(for: six, now: now, stale: false).blocks.allSatisfy { $0.candidates.allSatisfy { !$0.contains("↻") } }, "AG six omit countdown")
    let full = ModelQuotaBucket(id: "full", kind: .other, rawWindow: nil, durationMinutes: nil, remainingPercent: 100, resetsAt: now.addingTimeInterval(3600))
    let fullPlan = AntigravityUsageFormatter.layout(for: [ModelQuotaGroup(name: "x", shortName: "x", modelsSummary: nil, buckets: [full])], now: now, stale: false)
    try expect(fullPlan.blocks[0].level == .other && !fullPlan.blocks[0].candidates.joined().contains("↻"), "AG full omit countdown")
    try expect(plan.blocks[1].level == .weekly && combined.blocks[0].level == .fiveHour, "AG base accents")
}

private func checkCodexTitleResolution() throws {
    // 1. Catalog display_title wins over everything else.
    try expect(
        CodexTaskTitleResolver.resolve(
            catalogTitle: "## My request:\n修复 Glance 数据刷新",
            explicitName: "旧线程名",
            existingTitle: "Glance",
            workspaceName: "Glance",
            homeUsername: "whitney"
        ) == "修复 Glance 数据刷新",
        "catalog display_title must win"
    )
    // 2. Explicit thread name wins when catalog title is empty.
    try expect(
        CodexTaskTitleResolver.resolve(
            catalogTitle: "",
            explicitName: "排查 Codex 额度重连",
            existingTitle: "Codex 任务",
            workspaceName: "codex-touch-bar",
            homeUsername: "whitney"
        ) == "排查 Codex 额度重连",
        "explicit thread name must win when catalog title is empty"
    )
    // 3. Existing non-placeholder title is never overwritten by placeholder fallback.
    try expect(
        CodexTaskTitleResolver.resolve(
            catalogTitle: "",
            explicitName: "Codex 任务",
            existingTitle: "海南民生燃气调研稿润色",
            workspaceName: "企业报道",
            homeUsername: "whitney"
        ) == "海南民生燃气调研稿润色",
        "existing real title was clobbered by placeholder or workspace"
    )
    // 4. Meaningful workspace name is used before falling back to "Codex 任务".
    try expect(
        CodexTaskTitleResolver.resolve(
            catalogTitle: "",
            explicitName: nil,
            existingTitle: nil,
            workspaceName: "企业报道",
            homeUsername: "whitney"
        ) == "企业报道",
        "meaningful workspace fallback failed"
    )
    // 5. Generic home/dot/system directory names fall back to "Codex 任务".
    for generic in ["whitney", ".codex", "Codex", "Codex 任务", "/", ""] {
        try expect(
            CodexTaskTitleResolver.resolve(
                catalogTitle: "",
                explicitName: "",
                existingTitle: nil,
                workspaceName: generic,
                homeUsername: "whitney"
            ) == "Codex 任务",
            "generic workspace \(generic) should fall back to Codex 任务"
        )
    }
}

private func checkHookConfigSanitizer() throws {
    let sample = """
    [projects."/Users/whitney/Downloads/Glance"]
    trust_level = "trusted"

    # >>> CodexTouchBar status connection >>>
    [[hooks.SessionStart]]
    [[hooks.SessionStart.hooks]]
    type = "command"
    command = "'/Applications/Glance.app/Contents/MacOS/CodexTouchBar' --hook"
    timeout = 2
    async = true
    statusMessage = "Glance 正在同步状态"

    [[hooks.Stop]]
    [[hooks.Stop.hooks]]
    type = "command"
    command = "'/Applications/Glance.app/Contents/MacOS/CodexTouchBar' --hook"
    timeout = 2
    async = true
    statusMessage = "Glance 正在同步状态"

    [mcp_servers.node_repl]
    command = "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl"

    [mcp_servers.chrome-devtools]
    command = "npx"
    args = [
      "-y",
      "chrome-devtools-mcp@latest"
    ]
    # <<< CodexTouchBar status connection <<<
    """
    let cleaned = try HookConfigSanitizer.removingOwnedBlock(from: sample)
    try expect(!cleaned.contains("CodexTouchBar status connection"), "hook markers were not removed")
    try expect(!cleaned.contains("[[hooks.SessionStart]]") && !cleaned.contains("[[hooks.Stop]]"), "owned hooks were not removed")
    try expect(cleaned.contains("[mcp_servers.node_repl]"), "foreign node_repl section inside markers was lost")
    try expect(cleaned.contains("[mcp_servers.chrome-devtools]") && cleaned.contains("\"chrome-devtools-mcp@latest\""), "foreign multiline array section inside markers was lost")
    try expect(cleaned.contains("[projects.\"/Users/whitney/Downloads/Glance\"]"), "preceding config section was lost")

    do {
        _ = try HookConfigSanitizer.removingOwnedBlock(from: "# >>> CodexTouchBar status connection >>>\n[[hooks.Stop]]")
        throw CheckFailure.failed("malformed marker block was accepted")
    } catch HookConfigSanitizer.SanitizerError.malformedOwnedBlock { }
}

do {
    try checkAntigravityUsageParsing()
    try checkAntigravityInvalidData()
    try checkProviderBundleMap()
    try checkAntigravityFormatting()
    try checkHookAllowlist()
    try checkHookConfigSanitizer()
    try checkCodexTitleResolution()
    try checkRateLimits()
    try checkClaudeUsage()
    try checkClaudeInvalidDataAndTimes()
    try checkRefreshPolicy()
    try checkClaudeTaskStatuses()
    try checkClaudeSessionRegistry()
    print("CodexTouchBarCoreChecks passed")
} catch {
    fputs("CodexTouchBarCoreChecks failed: \(error)\n", stderr)
    exit(EXIT_FAILURE)
}

let modernCodex = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
let legacyCodex = "/Applications/ChatGPT.app/Contents/Resources/codex"
precondition(CodexExecutableLocator.find(applicationDirectories: ["/Applications"], isExecutable: { $0 == modernCodex || $0 == legacyCodex })?.path == modernCodex)
precondition(CodexExecutableLocator.find(applicationDirectories: ["/Applications"], isExecutable: { $0 == legacyCodex })?.path == legacyCodex)
precondition(CodexExecutableLocator.find(applicationDirectories: [], isExecutable: { $0 == "/opt/homebrew/bin/codex" })?.path == "/opt/homebrew/bin/codex")
precondition(CodexExecutableLocator.find(applicationDirectories: ["/Applications"], isExecutable: { _ in false }) == nil)
print("Codex executable discovery checks passed")
