import Darwin
import Foundation

public struct TandockDaemonPaths: Equatable, Sendable {
    public let dataRoot: URL
    public let runDirectory: URL
    public let socketURL: URL
    public let pidFileURL: URL
    public let databaseURL: URL
    public let tasksDirectory: URL
    public let pluginsDirectory: URL
    public let workflowsDirectory: URL
    public let worktreesDirectory: URL

    public init(
        dataRoot: URL,
        socketURL: URL? = nil,
        pidFileURL: URL? = nil
    ) {
        let root = dataRoot.standardizedFileURL
        self.dataRoot = root
        self.runDirectory = root.appendingPathComponent("run", isDirectory: true)
        self.socketURL = (socketURL ?? runDirectory.appendingPathComponent("tandockd.sock")).standardizedFileURL
        self.pidFileURL = (pidFileURL ?? runDirectory.appendingPathComponent("tandockd.pid")).standardizedFileURL
        self.databaseURL = root.appendingPathComponent("ycode.db").standardizedFileURL
        self.tasksDirectory = root.appendingPathComponent("tasks", isDirectory: true)
        self.pluginsDirectory = root.appendingPathComponent("plugins", isDirectory: true)
        self.workflowsDirectory = root.appendingPathComponent("workflows", isDirectory: true)
        self.worktreesDirectory = root.appendingPathComponent("worktrees", isDirectory: true)
    }

    public func taskArtifactsDirectory(todoID: String) -> URL {
        tasksDirectory.appendingPathComponent(todoID, isDirectory: true)
    }

    public func worktreeDirectory(todoID: String) -> URL {
        worktreesDirectory.appendingPathComponent(todoID, isDirectory: true)
    }
}

public struct TandockDaemonPIDMetadata: Codable, Equatable, Sendable {
    public let pid: Int32
    public let protocolVersion: Int
    public let daemonVersion: String
    public let socketPath: String
    public let startedAtMilliseconds: Int64

    public init(
        pid: Int32,
        protocolVersion: Int,
        daemonVersion: String,
        socketPath: String,
        startedAtMilliseconds: Int64
    ) {
        self.pid = pid
        self.protocolVersion = protocolVersion
        self.daemonVersion = daemonVersion
        self.socketPath = socketPath
        self.startedAtMilliseconds = startedAtMilliseconds
    }

    enum CodingKeys: String, CodingKey {
        case pid
        case protocolVersion = "protocol_version"
        case daemonVersion = "daemon_version"
        case socketPath = "socket_path"
        case startedAtMilliseconds = "started_at_ms"
    }

    public static func write(_ metadata: TandockDaemonPIDMetadata, to url: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(metadata)
        try data.write(to: url, options: .atomic)
    }

    public static func read(from url: URL) throws -> TandockDaemonPIDMetadata {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(TandockDaemonPIDMetadata.self, from: data)
    }

    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }
}
