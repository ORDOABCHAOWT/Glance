import Foundation

public enum CodexExecutableLocator {
    public static func find() -> URL? {
        let home = NSHomeDirectory()
        return find(applicationDirectories: ["/Applications", home + "/Applications"], homeDirectory: home)
    }

    public static func find(
        applicationDirectories: [String],
        homeDirectory: String? = nil,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> URL? {
        let relativePaths = [
            "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "Contents/Resources/codex",
        ]
        var candidates = applicationDirectories.flatMap { directory in
            ["ChatGPT.app", "Codex.app"].flatMap { app in
                relativePaths.map { directory + "/" + app + "/" + $0 }
            }
        } + ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        if let homeDirectory, !homeDirectory.isEmpty {
            candidates.append(homeDirectory + "/.local/bin/codex")
        }
        return candidates.first(where: isExecutable).map(URL.init(fileURLWithPath:))
    }
}
