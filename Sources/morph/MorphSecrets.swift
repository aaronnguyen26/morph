import Foundation

/// Loads runtime API keys and endpoints from environment variables or untracked local Secrets.plist files.
/// Never stores hardcoded secrets in source control.
public enum MorphSecrets {
    private static let plistDict: [String: String] = {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/morph/secrets.plist")
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url),
               let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                var result: [String: String] = [:]
                for (key, value) in dict {
                    if let str = value as? String {
                        result[key] = str
                    }
                }
                return result
            }
        }
        return [:]
    }()

    public static func value(env: String, plistKey: String) -> String? {
        if let envVal = ProcessInfo.processInfo.environment[env]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envVal.isEmpty {
            return envVal
        }
        if let plistVal = plistDict[plistKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plistVal.isEmpty {
            return plistVal
        }
        return nil
    }
}
