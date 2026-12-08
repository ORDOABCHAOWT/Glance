import Foundation

public enum AntigravityExecutableLocator {
    public static func find() -> URL? {
        find(homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    public static func find(homeDirectory: String, isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) -> URL? {
        [URL(fileURLWithPath: homeDirectory).appendingPathComponent(".local/bin/agy").path,
         "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
            .first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }
}
