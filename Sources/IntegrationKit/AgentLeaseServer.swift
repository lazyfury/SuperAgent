import AppCore
import AgentHookKit
import Darwin
import Foundation

/// Listens on a UNIX domain socket and feeds hook requests into an async
/// handler.
///
/// Socket I/O runs on private queues (never the main actor) so a slow client or
/// a long-running screen capture/OCR request cannot freeze the app UI or block
/// other connections. Each connection is read, dispatched and answered
/// independently; in-flight work is bounded to avoid thread/FD exhaustion.
public final class AgentLeaseServer: @unchecked Sendable {
    public typealias Handler = @Sendable (IPCRequest) async -> IPCResponse

    public enum ServerError: Error, LocalizedError, Equatable {
        case alreadyRunning
        case socketPathTooLong
        case system(String)

        public var errorDescription: String? {
            switch self {
            case .alreadyRunning:
                return "Super Agent is already listening on the hook socket."
            case .socketPathTooLong:
                return "Socket path is too long."
            case .system(let message):
                return message
            }
        }
    }

    private let socketPath: String
    private let handler: Handler
    private let lifecycleLock = NSLock()
    private let stateLock = NSLock()
    private let queue = DispatchQueue(label: "com.suke.superagent.ipc.server")
    private let clientQueue = DispatchQueue(label: "com.suke.superagent.ipc.clients", attributes: .concurrent)

    private var listenFD: Int32 = -1
    private var lockFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var activeConnections = 0
    private var _isRunning = false

    public static let maxConcurrentConnections = 32

    public init(socketURL: URL = SocketPath.defaultSocketURL(), handler: @escaping Handler) {
        self.socketPath = socketURL.path
        self.handler = handler
    }

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isRunning
    }

    public func start() throws {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard !isRunning else { return }

        let fm = FileManager.default
        let directory = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            throw ServerError.system(error.localizedDescription)
        }

        // Serialize concurrent starts with an advisory lock. Without it, two
        // processes can both pass the "socket not connectable" check, and the
        // second one can unlink the first one's freshly bound socket.
        let lockPath = socketPath + ".lock"
        let lfd = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard lfd >= 0 else {
            throw ServerError.system("open(\(lockPath)) errno \(errno)")
        }
        if flock(lfd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(lfd)
            if code == EWOULDBLOCK || code == EAGAIN {
                throw ServerError.alreadyRunning
            }
            throw ServerError.system("flock() errno \(code)")
        }
        chmod(lockPath, 0o600)

        func releaseLock() {
            flock(lfd, LOCK_UN)
            close(lfd)
        }

        // Refuse to steal the socket from a live instance that predates the
        // lock file (or was started by another tool).
        if fm.fileExists(atPath: socketPath), Self.canConnect(path: socketPath) {
            releaseLock()
            throw ServerError.alreadyRunning
        }
        unlink(socketPath)

        guard let address = UnixSocketAddress(path: socketPath) else {
            releaseLock()
            throw ServerError.socketPathTooLong
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let code = errno
            releaseLock()
            throw ServerError.system("socket() errno \(code)")
        }

        let bindResult = address.withSockaddr { bind(fd, $0, $1) }
        guard bindResult == 0 else {
            let code = errno
            close(fd)
            releaseLock()
            throw ServerError.system("bind() errno \(code)")
        }
        chmod(socketPath, 0o600)
        guard listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            unlink(socketPath)
            releaseLock()
            throw ServerError.system("listen() errno \(code)")
        }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in
            self?.acceptPending(listenFD: fd)
        }
        src.setCancelHandler {
            close(fd)
        }
        src.resume()

        stateLock.lock()
        listenFD = fd
        lockFD = lfd
        source = src
        _isRunning = true
        stateLock.unlock()
    }

    public func stop() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        stateLock.lock()
        guard _isRunning else {
            stateLock.unlock()
            return
        }
        _isRunning = false
        let src = source
        source = nil
        listenFD = -1
        let lfd = lockFD
        lockFD = -1
        stateLock.unlock()

        src?.cancel()
        unlink(socketPath)
        if lfd >= 0 {
            flock(lfd, LOCK_UN)
            close(lfd)
        }
    }

    private static func canConnect(path: String) -> Bool {
        guard let address = UnixSocketAddress(path: path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return address.withSockaddr { connect(fd, $0, $1) } == 0
    }

    // MARK: Accept / dispatch

    private func acceptPending(listenFD: Int32) {
        while true {
            var address = sockaddr_un()
            var length = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    accept(listenFD, sockaddrPointer, &length)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            guard beginConnection() else {
                close(clientFD)
                continue
            }
            clientQueue.async { [weak self] in
                guard let self else { close(clientFD); return }
                self.handleConnection(clientFD)
            }
        }
    }

    private func beginConnection() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard activeConnections < Self.maxConcurrentConnections else { return false }
        activeConnections += 1
        return true
    }

    private func endConnection() {
        stateLock.lock()
        activeConnections = max(0, activeConnections - 1)
        stateLock.unlock()
    }

    /// Reads one request on a client queue thread, then awaits the async handler
    /// and writes the response back on the client queue. Never blocks the main
    /// actor.
    private func handleConnection(_ fd: Int32) {
        // On macOS accepted sockets may inherit O_NONBLOCK from the listening
        // socket; restore blocking mode for the bounded read/write helpers.
        let currentFlags = fcntl(fd, F_GETFL, 0)
        if currentFlags >= 0 {
            _ = fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK)
        }

        // A client that disappears before reading our reply must not raise
        // SIGPIPE (whose default disposition would terminate the app).
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        // Only the current user may talk to us. Fail closed if credentials
        // cannot be verified.
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            finishConnection(fd, response: nil)
            return
        }

        // Capture the connecting process identity (macOS LOCAL_PEERPID) so
        // tools can show who is really asking, independent of self-reported
        // client names.
        var peerPID: pid_t = 0
        var peerPIDLength = socklen_t(MemoryLayout<pid_t>.size)
        let hasPeerPID = getsockopt(fd, 0 /* SOL_LOCAL */, 0x002 /* LOCAL_PEERPID */, &peerPID, &peerPIDLength) == 0
            && peerPID > 0

        guard let line = SocketIO.readLine(fd: fd, timeoutMs: 200, maxBytes: IPCCodec.maxLineBytes) else {
            finishConnection(fd, response: nil)
            return
        }
        guard var request = IPCCodec.decode(IPCRequest.self, from: line) else {
            finishConnection(fd, response: IPCResponse(ok: false, error: "bad request"))
            return
        }
        if hasPeerPID {
            request.peerPID = Int32(peerPID)
        }

        let handler = self.handler
        Task {
            let response = await handler(request)
            self.clientQueue.async {
                self.finishConnection(fd, response: response)
            }
        }
    }

    private func finishConnection(_ fd: Int32, response: IPCResponse?) {
        if let response {
            writeResponse(response, to: fd)
        }
        close(fd)
        endConnection()
    }

    private func writeResponse(_ response: IPCResponse, to fd: Int32) {
        guard let data = try? IPCCodec.encodeLine(response) else { return }
        _ = SocketIO.writeAll(fd: fd, data: data)
    }
}
