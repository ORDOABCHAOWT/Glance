import Foundation

public enum HookPacketParser {
    public enum ParseError: Error, Equatable {
        case invalidJSON
        case missingSessionID
        case missingEventName
    }

    /// Decodes only the small display allowlist. Sensitive hook fields are never copied.
    public static func parse(data: Data, now: Date = Date()) throws -> HookPacket {
        guard
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw ParseError.invalidJSON
        }

        guard let sessionID = nonempty(object["session_id"] as? String) else {
            throw ParseError.missingSessionID
        }
        guard let eventName = nonempty(object["hook_event_name"] as? String) else {
            throw ParseError.missingEventName
        }

        let turnID = nonempty(object["turn_id"] as? String)
        let toolName = sanitizedToolName(object["tool_name"] as? String)
        let workspaceName = sanitizedWorkspaceName(object["cwd"] as? String)

        return HookPacket(
            sessionID: sessionID,
            turnID: turnID,
            workspaceName: workspaceName,
            eventName: eventName,
            toolName: toolName,
            occurredAt: now
        )
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(160))
    }

    private static func sanitizedWorkspaceName(_ cwd: String?) -> String {
        guard let cwd = nonempty(cwd) else { return "Codex 任务" }
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        let cleaned = name.replacingOccurrences(of: "\n", with: " ")
        return cleaned.isEmpty ? "Codex 任务" : String(cleaned.prefix(42))
    }

    private static func sanitizedToolName(_ value: String?) -> String? {
        guard let value = nonempty(value) else { return nil }
        let leaf = value.split(separator: "_").last.map(String.init) ?? value
        return String(leaf.replacingOccurrences(of: "\n", with: " ").prefix(28))
    }
}

public enum HookConfigSanitizer {
    public static let beginMarker = "# >>> CodexTouchBar status connection >>>"
    public static let endMarker = "# <<< CodexTouchBar status connection <<<"
    public static let events = [
        "SessionStart",
        "SessionEnd",
        "UserPromptSubmit",
        "PreToolUse",
        "PermissionRequest",
        "PostToolUse",
        "PostCompact",
        "SubagentStop",
        "Stop",
    ]

    public enum SanitizerError: Error, Equatable {
        case malformedOwnedBlock
    }

    /// Removes only the Glance-owned marker block and `[[hooks.<Event>]]` entries,
    /// preserving any unrelated TOML sections (such as `[mcp_servers.*]`) that
    /// another tool may have inserted before the closing marker.
    public static func removingOwnedBlock(from text: String) throws -> String {
        let beginRanges = text.markerRanges(of: beginMarker)
        let endRanges = text.markerRanges(of: endMarker)
        if beginRanges.isEmpty && endRanges.isEmpty { return text }
        guard beginRanges.count == 1, endRanges.count == 1,
              let begin = beginRanges.first, let end = endRanges.first,
              begin.lowerBound < end.lowerBound else {
            throw SanitizerError.malformedOwnedBlock
        }

        let interior = String(text[begin.upperBound..<end.lowerBound])
        let preserved = extractUnownedSections(from: interior)

        var upper = end.upperBound
        if upper < text.endIndex, text[upper] == "\n" { upper = text.index(after: upper) }
        var result = text
        let replacement = preserved.isEmpty ? "" : (preserved + "\n")
        result.replaceSubrange(begin.lowerBound..<upper, with: replacement)
        while result.hasSuffix("\n\n\n") { result.removeLast() }
        return result
    }

    private static let ownedHeaders: Set<String> = {
        var set = Set<String>()
        for event in events {
            set.insert("[[hooks.\(event)]]".lowercased())
            set.insert("[[hooks.\(event).hooks]]".lowercased())
        }
        return set
    }()

    private static func extractUnownedSections(from interior: String) -> String {
        let lines = interior.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var kept: [String] = []
        var keepingSection = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let header = normalizedTableHeader(trimmed) {
                keepingSection = !ownedHeaders.contains(header.lowercased())
            }
            if keepingSection {
                kept.append(line)
            }
        }
        while kept.first?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            kept.removeFirst()
        }
        while kept.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            kept.removeLast()
        }
        return kept.joined(separator: "\n")
    }

    private static func normalizedTableHeader(_ trimmedLine: String) -> String? {
        guard trimmedLine.hasPrefix("["), !trimmedLine.contains("=") else { return nil }
        let withoutComment: String
        if let hashIndex = trimmedLine.firstIndex(of: "#"), !trimmedLine[..<hashIndex].contains("\"") {
            withoutComment = String(trimmedLine[..<hashIndex]).trimmingCharacters(in: .whitespaces)
        } else {
            withoutComment = trimmedLine
        }
        guard withoutComment.hasSuffix("]"), withoutComment.count >= 3 else { return nil }
        return withoutComment
    }
}

private extension String {
    func markerRanges(of needle: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        var search = startIndex..<endIndex
        while let range = range(of: needle, range: search) {
            result.append(range)
            search = range.upperBound..<endIndex
        }
        return result
    }
}
