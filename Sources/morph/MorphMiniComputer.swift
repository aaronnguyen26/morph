import Foundation

/// Directory layout for Morph's isolated local mini-computer node (`~/.morph/node/`).
public struct MorphNodePaths: Sendable, Equatable {
    public let homeURL: URL
    public let desktopURL: URL
    public let documentsURL: URL
    public let downloadsURL: URL
    public let tmpURL: URL
    public let workspaceURL: URL
    public let browserSnapshotURL: URL

    public init(homeURL: URL) {
        self.homeURL = homeURL
        self.desktopURL = homeURL.appendingPathComponent("Desktop", isDirectory: true)
        self.documentsURL = homeURL.appendingPathComponent("Documents", isDirectory: true)
        self.downloadsURL = homeURL.appendingPathComponent("Downloads", isDirectory: true)
        self.tmpURL = homeURL.appendingPathComponent("tmp", isDirectory: true)
        self.workspaceURL = homeURL.appendingPathComponent("workspace", isDirectory: true)
        self.browserSnapshotURL = homeURL.appendingPathComponent("browser_snapshot.png", isDirectory: false)
    }
}

/// Provisions and configures Morph's isolated local mini-computer environment (`~/.morph/node/`).
public enum MorphMiniComputer {
    /// Returns `~/.morph/node` in production, or a dedicated temp directory in `MORPH_TEST_MODE=1` / `xctest`.
    public static func nodeHomeURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isTesting: Bool = MorphEnvironment.isTestingEnvironment
    ) -> URL {
        if isTesting {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("morph-test-node", isDirectory: true)
        }
        return homeDirectory
            .appendingPathComponent(".morph", isDirectory: true)
            .appendingPathComponent("node", isDirectory: true)
    }

    /// Computes the node directory layout without creating directories on disk.
    public static func paths(at homeURL: URL? = nil) -> MorphNodePaths {
        MorphNodePaths(homeURL: homeURL ?? nodeHomeURL())
    }

    /// Ensures `~/.morph/node/` and its subdirectories (`Desktop`, `Documents`, `Downloads`, `tmp`, `workspace`) exist.
    @discardableResult
    public static func provisionNode(
        at homeURL: URL? = nil,
        fileManager: FileManager = .default
    ) -> MorphNodePaths {
        let nodePaths = paths(at: homeURL)
        let directories = [
            nodePaths.homeURL,
            nodePaths.desktopURL,
            nodePaths.documentsURL,
            nodePaths.downloadsURL,
            nodePaths.tmpURL,
            nodePaths.workspaceURL
        ]
        for dir in directories {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return nodePaths
    }

    /// Builds the environment dictionary for `run_shell` commands inside Morph's mini-computer node.
    public static func shellEnvironment(
        for nodePaths: MorphNodePaths,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = baseEnvironment
        env["MORPH_NODE_HOME"] = nodePaths.homeURL.path
        env["MORPH_NODE_WORKSPACE"] = nodePaths.workspaceURL.path
        env["TMPDIR"] = nodePaths.tmpURL.path
        return env
    }
}
