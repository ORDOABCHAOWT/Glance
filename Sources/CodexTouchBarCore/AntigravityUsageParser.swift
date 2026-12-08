import Foundation
import CoreFoundation

public enum AntigravityUsageParser {
    public enum ParseError: Error, Equatable { case invalidResponse, unavailable, missingUsage }
    public static let maximumInputSize = 1_048_576

    public static func parse(_ data: Data) throws -> [ModelQuotaGroup] {
        guard data.count <= maximumInputSize,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ParseError.invalidResponse }
        guard object["status"] as? String == "SUCCESS" else { throw ParseError.unavailable }
        guard let command = object["command"] as? [String: Any], command["name"] as? String == "usage",
              let body = command["data"] as? [String: Any], let groups = body["groups"] as? [Any] else { throw ParseError.invalidResponse }
        let iso = ISO8601DateFormatter()
        let fractionalISO = ISO8601DateFormatter()
        fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func clean(_ text: String, limit: Int) -> String {
            String(String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
        }
        let result: [ModelQuotaGroup] = groups.enumerated().compactMap { groupIndex, rawGroup in
            guard let group = rawGroup as? [String: Any], let rawName = group["name"] as? String,
                  let rawBuckets = group["buckets"] as? [Any] else { return nil }
            let name = clean(rawName, limit: 60)
            guard !name.isEmpty else { return nil }
            var short = name
            if short.lowercased().hasSuffix("models") { short = String(short.dropLast(6)) }
            short = short.replacingOccurrences(of: " and ", with: "/").trimmingCharacters(in: .whitespacesAndNewlines)
            if short.isEmpty { short = String(name.prefix(16)) }
            let summary = (group["description"] as? String).map { text -> String in
                let prefix = "Models within this group: "
                return clean(text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text, limit: 200)
            }
            let buckets: [ModelQuotaBucket] = rawBuckets.enumerated().compactMap { bucketIndex, rawBucket in
                guard let bucket = rawBucket as? [String: Any], let number = bucket["remaining_fraction"] as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                let fraction = number.doubleValue
                guard fraction.isFinite, (-0.000001...1.000001).contains(fraction) else { return nil }
                let window = bucket["window"] as? String
                let kind: QuotaKind = window == "5h" ? .fiveHour : window == "weekly" ? .weekly : .other
                let reset = (bucket["reset_time"] as? String).flatMap { fractionalISO.date(from: $0) ?? iso.date(from: $0) }
                let rawID = bucket["id"] as? String
                let id = rawID.flatMap { $0.count <= 64 ? $0 : nil } ?? "g\(groupIndex)-\(bucketIndex)"
                return ModelQuotaBucket(id: id, kind: kind, rawWindow: window, durationMinutes: kind == .fiveHour ? 300 : kind == .weekly ? 10_080 : nil,
                                        remainingPercent: Int((min(1, max(0, fraction)) * 100).rounded()), resetsAt: reset)
            }
            guard !buckets.isEmpty else { return nil }
            let ordered = [QuotaKind.fiveHour, .weekly, .other].flatMap { kind in buckets.filter { $0.kind == kind } }
            return ModelQuotaGroup(name: name, shortName: short, modelsSummary: summary, buckets: ordered)
        }
        guard !result.isEmpty else { throw ParseError.missingUsage }
        return result
    }
}
