import Foundation

/// Loads runtime API keys and endpoints from environment variables, optional .env files, or untracked local Secrets.plist files.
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

    private static let dotEnvDict: [String: String] = {
        var candidates: [URL] = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/morph/.env")
        ]
        if !MorphEnvironment.isTestingEnvironment {
            candidates.append(
                URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                    .appendingPathComponent(".env")
            )
        }
        var result: [String: String] = [:]
        for url in candidates {
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for rawLine in content.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty || line.hasPrefix("#") { continue }
                guard let eqIdx = line.firstIndex(of: "=") else { continue }
                let key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                var val = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                    if val.count >= 2 {
                        val = String(val.dropFirst().dropLast())
                    }
                }
                if !key.isEmpty && !val.isEmpty && result[key] == nil {
                    result[key] = val
                }
            }
        }
        return result
    }()

    public static func value(env: String, plistKey: String) -> String? {
        if let envVal = ProcessInfo.processInfo.environment[env]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envVal.isEmpty {
            return envVal
        }
        if let dotEnvVal = dotEnvDict[env]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !dotEnvVal.isEmpty {
            return dotEnvVal
        }
        if let plistVal = plistDict[plistKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plistVal.isEmpty {
            return plistVal
        }
        return nil
    }

    /// Resolves optional Google OAuth2 client credentials from env/secrets or local oauth_client.json files.
    /// Returns nil when unconfigured so Morph can cleanly use WebKit session sync without failing.
    public static func googleOAuthClientCredentials() -> (clientId: String, clientSecret: String)? {
        if let cid = value(env: "MORPH_GOOGLE_CLIENT_ID", plistKey: "MORPH_GOOGLE_CLIENT_ID"),
           let csec = value(env: "MORPH_GOOGLE_CLIENT_SECRET", plistKey: "MORPH_GOOGLE_CLIENT_SECRET") {
            return (cid, csec)
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".config/morph/oauth_client.json"),
            home.appendingPathComponent(".config/google-mcp/oauth_client.json")
        ]
        for url in candidates {
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let payload = (json["installed"] as? [String: Any])
                ?? (json["web"] as? [String: Any])
                ?? json
            if let cid = (payload["client_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let csec = (payload["client_secret"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !cid.isEmpty, !csec.isEmpty {
                return (cid, csec)
            }
        }
        return nil
    }
}
