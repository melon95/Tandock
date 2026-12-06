import Darwin
import Foundation
import TandockEngine

struct DaemonCLIOptions {
    let dataRoot: URL
    let socketURL: URL?
    let pidFileURL: URL?
    let showVersion: Bool
    let showHelp: Bool

    static func parse(arguments: [String] = CommandLine.arguments) -> DaemonCLIOptions {
        let dataRoot = TandockDataRootResolver.resolve(arguments: arguments)
        var socketURL: URL?
        var pidFileURL: URL?
        var showVersion = false
        var showHelp = false

        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--socket" where index + 1 < arguments.count:
                socketURL = URL(fileURLWithPath: arguments[index + 1]).standardizedFileURL
                index += 2
            case "--pid-file" where index + 1 < arguments.count:
                pidFileURL = URL(fileURLWithPath: arguments[index + 1]).standardizedFileURL
                index += 2
            case "--version", "-v":
                showVersion = true
                index += 1
            case "--help", "-h":
                showHelp = true
                index += 1
            default:
                index += 1
            }
        }

        return DaemonCLIOptions(
            dataRoot: dataRoot,
            socketURL: socketURL,
            pidFileURL: pidFileURL,
            showVersion: showVersion,
            showHelp: showHelp
        )
    }
}

private func printUsage() {
    let text = """
    Usage: tandockd [options]
      --data-root <path>   Override Tandock data root directory
      --socket <path>      Override Unix domain socket path
      --pid-file <path>    Override PID metadata file path
      --version, -v        Print daemon version and protocol version
      --help, -h           Show this help message
    """
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

private func logStderr(_ message: String) {
    FileHandle.standardError.write(Data(("[tandockd] " + message + "\n").utf8))
}

let options = DaemonCLIOptions.parse()
if options.showHelp {
    printUsage()
    exit(0)
}
if options.showVersion {
    let text = "tandockd \(TandockBuildInfo.version) (protocol v\(TandockDaemonProtocol.protocolVersion))\n"
    FileHandle.standardOutput.write(Data(text.utf8))
    exit(0)
}

let paths = TandockDaemonPaths(
    dataRoot: options.dataRoot,
    socketURL: options.socketURL,
    pidFileURL: options.pidFileURL
)

do {
    let server = try TandockDaemonServer(paths: paths)
    try server.start()
    logStderr("listening on \(paths.socketURL.path) (pid=\(getpid()), protocol=v\(TandockDaemonProtocol.protocolVersion))")

    let shutdownSemaphore = DispatchSemaphore(value: 0)
    let signalQueue = DispatchQueue(label: "dev.tandock.daemon.signals")

    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)

    let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
    sigIntSource.setEventHandler {
        logStderr("received SIGINT, shutting down")
        shutdownSemaphore.signal()
    }
    sigIntSource.resume()

    let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
    sigTermSource.setEventHandler {
        logStderr("received SIGTERM, shutting down")
        shutdownSemaphore.signal()
    }
    sigTermSource.resume()

    shutdownSemaphore.wait()
    sigIntSource.cancel()
    sigTermSource.cancel()
    server.stop()
    logStderr("stopped cleanly")
    exit(0)
} catch {
    logStderr("fatal error: \(error.localizedDescription)")
    exit(1)
}
