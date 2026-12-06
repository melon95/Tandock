import Darwin
import Foundation

public enum TandockDaemonTransportError: LocalizedError, Equatable, Sendable {
    case socketPathTooLong(String)
    case socketCreationFailed(Int32)
    case bindFailed(String, Int32)
    case listenFailed(Int32)
    case connectFailed(String, Int32)
    case ioFailed(Int32)
    case connectionClosed
    case invalidResponse(String)
    case alreadyRunning

    public var errorDescription: String? {
        switch self {
        case let .socketPathTooLong(path):
            "Unix domain socket path exceeds macOS limit: \(path)"
        case let .socketCreationFailed(code):
            "Failed to create Unix socket (errno=\(code): \(String(cString: strerror(code))))"
        case let .bindFailed(path, code):
            "Failed to bind Unix socket at \(path) (errno=\(code): \(String(cString: strerror(code))))"
        case let .listenFailed(code):
            "Failed to listen on Unix socket (errno=\(code): \(String(cString: strerror(code))))"
        case let .connectFailed(path, code):
            "Failed to connect to Unix socket at \(path) (errno=\(code): \(String(cString: strerror(code))))"
        case let .ioFailed(code):
            "Socket I/O failed (errno=\(code): \(String(cString: strerror(code))))"
        case .connectionClosed:
            "Unix socket connection closed unexpectedly"
        case let .invalidResponse(reason):
            "Invalid JSON-RPC response: \(reason)"
        case .alreadyRunning:
            "Daemon server is already running"
        }
    }
}

enum UnixDomainSocketSupport {
    static func makeAddress(path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let maxBytes = MemoryLayout.size(ofValue: address.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxBytes else {
            throw TandockDaemonTransportError.socketPathTooLong(path)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathBytes.enumerated() {
                rawBuffer[index] = byte
            }
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    static func disableSigPipe(fd: Int32) {
        var value: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    static func setTimeout(fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written > 0 {
                    totalWritten += written
                } else if written < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    throw TandockDaemonTransportError.ioFailed(err)
                } else {
                    throw TandockDaemonTransportError.connectionClosed
                }
            }
        }
    }
}

public final class TandockDaemonServer: @unchecked Sendable {
    public let paths: TandockDaemonPaths
    public let dispatcher: TandockDaemonDispatcher

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var isRunning = false
    private var activeClientFDs: Set<Int32> = []
    private let acceptQueue = DispatchQueue(label: "dev.tandock.daemon.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "dev.tandock.daemon.client", qos: .userInitiated, attributes: .concurrent)
    private let acceptLoopFinished = DispatchSemaphore(value: 0)
    private var didStartAcceptLoop = false

    public init(
        paths: TandockDaemonPaths,
        repository: TandockTaskRepository? = nil,
        daemonVersion: String = TandockBuildInfo.version,
        pluginRuntimeConfig: TandockPluginRuntimeConfig = TandockPluginRuntimeConfig()
    ) throws {
        self.paths = paths
        let repo = try repository ?? TandockTaskRepository(databaseURL: paths.databaseURL)
        self.dispatcher = TandockDaemonDispatcher(
            repository: repo,
            paths: paths,
            daemonVersion: daemonVersion,
            pluginRuntimeConfig: pluginRuntimeConfig
        )
    }

    deinit {
        stop()
    }

    public var running: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRunning
    }

    public func start() throws {
        signal(SIGPIPE, SIG_IGN)
        lock.lock()
        if isRunning {
            lock.unlock()
            throw TandockDaemonTransportError.alreadyRunning
        }
        lock.unlock()

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: paths.socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: paths.pidFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let socketPath = paths.socketURL.path
        if fileManager.fileExists(atPath: socketPath) {
            _ = Darwin.unlink(socketPath)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw TandockDaemonTransportError.socketCreationFailed(errno)
        }
        UnixDomainSocketSupport.disableSigPipe(fd: fd)

        var address = try UnixDomainSocketSupport.makeAddress(path: socketPath)
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            throw TandockDaemonTransportError.bindFailed(socketPath, err)
        }

        _ = Darwin.chmod(socketPath, mode_t(0o600))

        guard Darwin.listen(fd, 128) == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            _ = Darwin.unlink(socketPath)
            throw TandockDaemonTransportError.listenFailed(err)
        }

        let pidMetadata = TandockDaemonPIDMetadata(
            pid: getpid(),
            protocolVersion: TandockDaemonProtocol.protocolVersion,
            daemonVersion: dispatcher.daemonVersion,
            socketPath: socketPath,
            startedAtMilliseconds: dispatcher.startedAtMilliseconds
        )
        do {
            try TandockDaemonPIDMetadata.write(pidMetadata, to: paths.pidFileURL)
        } catch {
            _ = Darwin.close(fd)
            _ = Darwin.unlink(socketPath)
            throw error
        }

        lock.lock()
        listenFD = fd
        isRunning = true
        didStartAcceptLoop = true
        lock.unlock()

        acceptQueue.async { [weak self] in
            self?.runAcceptLoop(listenFD: fd)
        }
    }

    public func stop() {
        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }
        isRunning = false
        let fd = listenFD
        listenFD = -1
        let clients = activeClientFDs
        activeClientFDs.removeAll()
        let shouldWait = didStartAcceptLoop
        didStartAcceptLoop = false
        lock.unlock()

        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            _ = Darwin.close(fd)
        }
        for clientFD in clients {
            _ = Darwin.shutdown(clientFD, SHUT_RDWR)
            _ = Darwin.close(clientFD)
        }
        if shouldWait {
            _ = acceptLoopFinished.wait(timeout: .now() + .seconds(2))
        }
        dispatcher.shutdown()
        _ = Darwin.unlink(paths.socketURL.path)
        try? FileManager.default.removeItem(at: paths.pidFileURL)
    }

    private func runAcceptLoop(listenFD: Int32) {
        defer { acceptLoopFinished.signal() }
        while running {
            var pollFD = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let pollResult = Darwin.poll(&pollFD, 1, 100)
            if pollResult == 0 {
                continue
            }
            if pollResult < 0 {
                if errno == EINTR { continue }
                break
            }
            if (pollFD.revents & Int16(POLLNVAL | POLLERR | POLLHUP)) != 0 {
                break
            }
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                if !running { break }
                continue
            }
            UnixDomainSocketSupport.disableSigPipe(fd: clientFD)
            registerClient(clientFD)
            clientQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer {
            unregisterClient(fd)
            _ = Darwin.close(fd)
        }

        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 8_192)
        let maxLineBytes = 4 * 1024 * 1024

        while running {
            let bytesRead = Darwin.read(fd, &chunk, chunk.count)
            if bytesRead > 0 {
                pending.append(contentsOf: chunk[0..<bytesRead])
                while let newlineIndex = pending.firstIndex(of: 0x0A) {
                    let lineData = pending.subdata(in: 0..<newlineIndex)
                    pending.removeSubrange(0...newlineIndex)
                    if lineData.isEmpty { continue }
                    let responseData = dispatcher.handle(lineData: lineData)
                    do {
                        try UnixDomainSocketSupport.writeAll(fd: fd, data: responseData)
                    } catch {
                        return
                    }
                }
                if pending.count > maxLineBytes {
                    let errorResponse = JSONRPCResponse(
                        id: .null,
                        error: JSONRPCError(code: JSONRPCError.invalidRequest, message: "Request frame exceeds maximum size")
                    )
                    if var data = try? JSONEncoder().encode(errorResponse) {
                        data.append(0x0A)
                        try? UnixDomainSocketSupport.writeAll(fd: fd, data: data)
                    }
                    return
                }
            } else if bytesRead == 0 {
                if !pending.isEmpty {
                    let responseData = dispatcher.handle(lineData: pending)
                    try? UnixDomainSocketSupport.writeAll(fd: fd, data: responseData)
                }
                return
            } else {
                if errno == EINTR { continue }
                return
            }
        }
    }

    private func registerClient(_ fd: Int32) {
        lock.lock()
        activeClientFDs.insert(fd)
        lock.unlock()
    }

    private func unregisterClient(_ fd: Int32) {
        lock.lock()
        activeClientFDs.remove(fd)
        lock.unlock()
    }
}
