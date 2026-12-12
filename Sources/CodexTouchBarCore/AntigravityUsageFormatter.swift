import Foundation

public enum AntigravityBlockMode: Equatable, Sendable { case perBucket, perGroup }
public enum AntigravityAccentLevel: Equatable, Sendable { case fiveHour, weekly, other, low, critical }
public struct AntigravityBlock: Equatable, Sendable {
    public let groupIndex: Int
    public let bucketIndex: Int?
    public let isGroupEnd: Bool
    public let candidates: [String]
    public let accessibilityText: String
    public let level: AntigravityAccentLevel
}
public struct AntigravityLayoutPlan: Equatable, Sendable {
    public let mode: AntigravityBlockMode
    public let blocks: [AntigravityBlock]
    public let hiddenGroupCount: Int
}

public enum AntigravityUsageFormatter {
    public static let maximumBlocks = 6
    public static func mode(for groups: [ModelQuotaGroup]) -> AntigravityBlockMode {
        if !groups.isEmpty && groups.allSatisfy({ $0.buckets.map(\.kind) == [.fiveHour, .weekly] }) { return .perGroup }
        return groups.reduce(0) { $0 + $1.buckets.count } <= maximumBlocks ? .perBucket : .perGroup
    }
    public static func shortAbbreviation(for shortName: String, allShortNames: [String]) -> String {
        func base(_ name: String) -> String { String(name.prefix { $0 != "/" && $0 != " " }.prefix(8)) }
        let abbreviation = base(shortName)
        return allShortNames.filter { base($0) == abbreviation }.count > 1 ? String(shortName.prefix(8)) : abbreviation
    }
    public static func countdown(until: Date, now: Date) -> String? {
        guard until > now else { return nil }
        let minutes = Int(min(Double(Int.max / 60), until.timeIntervalSince(now) / 60))
        if minutes == 0 { return "<1分" }
        if minutes < 60 { return "\(minutes)分" }
        if minutes < 1440 { return "\(minutes / 60)h\(String(format: "%02d", minutes % 60))" }
        return "\(minutes / 1440)天\(minutes % 1440 / 60)h"
    }
    public static func diagnosticSummary(_ groups: [ModelQuotaGroup]) -> String {
        groups.enumerated().flatMap { index, group in
            group.buckets.map { "g\(index + 1).\($0.kind.rawValue)=\($0.remainingPercent)%" }
        }.joined(separator: " ")
    }
    private static func label(_ kind: QuotaKind) -> String {
        switch kind { case .fiveHour: return "5h"; case .weekly: return "周"; case .other: return "额度" }
    }
    public static func level(_ buckets: [ModelQuotaBucket]) -> AntigravityAccentLevel {
        let minimum = buckets.map(\.remainingPercent).min() ?? 100
        if minimum < 10 { return .critical }
        if minimum < 25 { return .low }
        if buckets.contains(where: { $0.kind == .fiveHour }) { return .fiveHour }
        return buckets.contains(where: { $0.kind == .weekly }) ? .weekly : .other
    }
    private static func accessibility(_ group: ModelQuotaGroup, buckets: [ModelQuotaBucket], now: Date, stale: Bool) -> String {
        var parts = [group.name]
        for bucket in buckets {
            let window = bucket.kind == .fiveHour ? "5小时" : bucket.kind == .weekly ? "本周" : "额度"
            parts.append("\(window)剩余 \(bucket.remainingPercent)%")
            if let reset = bucket.resetsAt {
                if reset > now {
                    let minutes = Int(min(Double(Int.max / 60), reset.timeIntervalSince(now) / 60))
                    let time = minutes < 60 ? "\(minutes) 分钟" : minutes < 1440 ? "\(minutes / 60) 小时 \(minutes % 60) 分钟" : "\(minutes / 1440) 天 \(minutes % 1440 / 60) 小时"
                    parts.append("约 \(time)后重置")
                } else { parts.append("已到重置时间") }
            } else { parts.append("尚未开始计时") }
        }
        parts.append("点按刷新")
        if stale { parts.append("旧数据") }
        return parts.joined(separator: "，")
    }
    public static func layout(for groups: [ModelQuotaGroup], now: Date, stale: Bool) -> AntigravityLayoutPlan {
        let mode = mode(for: groups)
        let total = groups.reduce(0) { $0 + $1.buckets.count }
        let names = groups.map(\.shortName)
        func candidates(_ raw: [String]) -> [String] {
            var seen = Set<String>()
            return raw.filter { !$0.isEmpty && seen.insert($0).inserted }.map { $0 + (stale ? "·旧" : "") }
        }
        var blocks: [AntigravityBlock] = []
        for (gi, group) in groups.enumerated() {
            let short = group.shortName
            let abbreviation = shortAbbreviation(for: short, allShortNames: names)
            if mode == .perBucket {
                for (bi, bucket) in group.buckets.enumerated() {
                    let tail = "\(label(bucket.kind)) \(bucket.remainingPercent)%"
                    var texts: [String] = []
                    if total <= 4, bucket.remainingPercent < 100, let reset = bucket.resetsAt, let time = countdown(until: reset, now: now) {
                        texts.append("\(short) \(tail) ↻\(time)")
                    }
                    texts.append("\(short) \(tail)")
                    if abbreviation != short { texts.append("\(abbreviation) \(tail)") }
                    texts.append(tail)
                    blocks.append(AntigravityBlock(groupIndex: gi, bucketIndex: bi, isGroupEnd: bi == group.buckets.count - 1, candidates: candidates(texts), accessibilityText: accessibility(group, buckets: [bucket], now: now, stale: stale), level: level([bucket])))
                }
            } else if blocks.count < maximumBlocks {
                let tails = group.buckets.map { "\(label($0.kind)) \($0.remainingPercent)%" }
                let tail = tails.joined(separator: " ")
                var texts = [([short] + tails).joined(separator: " · "), "\(short) \(tail)"]
                if abbreviation != short { texts.append("\(abbreviation) \(tail)") }
                texts += [tail, tail.replacingOccurrences(of: "%", with: "")]
                blocks.append(AntigravityBlock(groupIndex: gi, bucketIndex: nil, isGroupEnd: true, candidates: candidates(texts), accessibilityText: accessibility(group, buckets: group.buckets, now: now, stale: stale), level: level(group.buckets)))
            }
        }
        return AntigravityLayoutPlan(mode: mode, blocks: blocks, hiddenGroupCount: mode == .perGroup ? max(0, groups.count - maximumBlocks) : 0)
    }
}
