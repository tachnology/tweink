import Foundation

/// Atomic JSON configuration persistence for `AppConfig` and per-device profiles.
public final class ConfigStore {
    public let url: URL

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("dasung-touch", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    public init(url: URL = ConfigStore.defaultURL) {
        self.url = url
    }

    public func load() -> AppConfig {
        guard let data = try? Data(contentsOf: url) else {
            return AppConfig()
        }
        let decoder = JSONDecoder()
        return (try? decoder.decode(AppConfig.self, from: data)) ?? AppConfig()
    }

    public func save(_ config: AppConfig) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
