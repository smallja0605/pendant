import Foundation
import Network
import os

/// The local HTTP server of the external interface: one listener on 127.0.0.1 (never any other address), one request per
/// connection (`Connection: close`). It only moves bytes: parsing is `HTTPParser`, the answers come from `ExternalAPIRouter`.
final class ExternalAPIServer: @unchecked Sendable {
    static let defaultPort: UInt16 = 47017
    /// A connection that has not delivered a whole request by then is dropped.
    private static let requestTimeout: TimeInterval = 10

    private static let log = Logger(subsystem: "com.smallja.pendant", category: "external-api")
    private let queue = DispatchQueue(label: "pendant.external-api")
    private let router: @Sendable (APIRequest) async -> APIResponse
    private let state = OSAllocatedUnfairLock(initialState: State())
    private struct State {
        var listener: NWListener?
        var port: UInt16?
        /// Between `start` and `stop`: a listener that ends by itself is replaced.
        var wanted = false
        /// Connections that follow their events (Server-Sent Events), per app.
        var streams: [String: [NWConnection]] = [:]
    }
    /// An app may follow its events on a few connections at once; the oldest goes when a new one comes.
    static let maxStreamsPerApp = 4
    private static let keepAliveInterval: TimeInterval = 20

    /// `router` answers one request (it hops to the main actor itself).
    init(router: @escaping @Sendable (APIRequest) async -> APIResponse) {
        self.router = router
    }

    /// The port the server listens on (nil while it is not running).
    var port: UInt16? { state.withLock { $0.port } }
    var isRunning: Bool { port != nil }

    /// Starts listening; port 0 lets the system pick one. Returns the port, or nil when it could not start (e.g. the port is taken).
    /// Once started, a listener the system drops (a network change, sleep) is brought back on the same port until `stop()`.
    @discardableResult
    func start(port requested: UInt16) -> UInt16? {
        stop()
        state.withLock { $0.wanted = true }
        let ready = DispatchSemaphore(value: 0)
        launch(port: requested, ready: ready)
        _ = ready.wait(timeout: .now() + 3)
        return port
    }

    private func launch(port requested: UInt16, ready: DispatchSemaphore?) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: requested) ?? .any)
        parameters.acceptLocalOnly = true
        guard let listener = try? NWListener(using: parameters) else {
            ready?.signal()
            return
        }
        listener.stateUpdateHandler = { [weak self] newState in
            Self.log.notice("listener state: \(String(describing: newState), privacy: .public)")
            switch newState {
            case .ready:
                self?.state.withLock { $0.port = listener.port?.rawValue }
                ready?.signal()
            case .failed, .cancelled:
                self?.listenerEnded(listener, port: listener.port?.rawValue ?? requested)
                ready?.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        state.withLock { $0.listener = listener }
        listener.start(queue: queue)
    }

    private func listenerEnded(_ listener: NWListener, port: UInt16) {
        let again = state.withLock { state -> Bool in
            guard state.listener === listener else { return false }
            state.listener = nil
            state.port = nil
            return state.wanted
        }
        guard again else { return }
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, state.withLock({ $0.wanted && $0.listener == nil }) else { return }
            Self.log.notice("listener restarting on \(port)")
            launch(port: port, ready: nil)
        }
    }

    /// Tests: ends the current listener the way the system would, to see that it comes back.
    func dropListenerForTesting() {
        state.withLock { $0.listener }?.cancel()
    }

    func stop() {
        let (listener, streams) = state.withLock { state -> (NWListener?, [NWConnection]) in
            defer { state = State() }
            return (state.listener, state.streams.values.flatMap { $0 })
        }
        listener?.cancel()
        streams.forEach { $0.cancel() }
    }

    // MARK: Event streams

    /// Writes one Server-Sent Events message to every connection of the app.
    func publish(appID: String, data: Data) {
        let connections = state.withLock { $0.streams[appID] ?? [] }
        for connection in connections {
            connection.send(content: data, completion: .contentProcessed { [weak self] error in
                if error != nil { self?.dropStream(connection, appID: appID) }
            })
        }
    }

    /// Ends the app's streams (it was removed).
    func closeStreams(appID: String) {
        let connections = state.withLock { $0.streams.removeValue(forKey: appID) ?? [] }
        connections.forEach { $0.cancel() }
    }

    func streamCount(appID: String) -> Int { state.withLock { $0.streams[appID]?.count ?? 0 } }

    private func register(_ connection: NWConnection, appID: String) {
        let evicted = state.withLock { state -> NWConnection? in
            var list = state.streams[appID] ?? []
            list.append(connection)
            let old = list.count > Self.maxStreamsPerApp ? list.removeFirst() : nil
            state.streams[appID] = list
            return old
        }
        evicted?.cancel()
        watch(connection, appID: appID)
        scheduleKeepAlive()
    }

    /// The app hung up (or the connection broke): forget it.
    private func watch(_ connection: NWConnection, appID: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
            if isComplete || error != nil {
                self?.dropStream(connection, appID: appID)
            } else {
                self?.watch(connection, appID: appID)
            }
        }
    }

    private func dropStream(_ connection: NWConnection, appID: String) {
        state.withLock { state in
            state.streams[appID]?.removeAll { $0 === connection }
            if state.streams[appID]?.isEmpty == true { state.streams[appID] = nil }
        }
        connection.cancel()
    }

    /// A comment line now and then keeps idle connections from being cut by proxies and shows dead ones.
    private func scheduleKeepAlive() {
        queue.asyncAfter(deadline: .now() + Self.keepAliveInterval) { [weak self] in
            guard let self else { return }
            let all = state.withLock { $0.streams }
            guard !all.isEmpty else { return }
            for (appID, connections) in all { connections.forEach { publishComment(to: $0, appID: appID) } }
            scheduleKeepAlive()
        }
    }

    private func publishComment(to connection: NWConnection, appID: String) {
        connection.send(content: Data(": ping\n\n".utf8), completion: .contentProcessed { [weak self] error in
            if error != nil { self?.dropStream(connection, appID: appID) }
        })
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        let deadline = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + Self.requestTimeout, execute: deadline)
        receive(connection, buffer: Data(), deadline: deadline)
    }

    private func receive(_ connection: NWConnection, buffer: Data, deadline: DispatchWorkItem) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch HTTPParser.parse(buffer) {
            case let .request(request):
                deadline.cancel()
                Task {
                    let response = await self.router(request)
                    self.send(response, on: connection)
                }
            case let .failure(response):
                deadline.cancel()
                send(response, on: connection)
            case .incomplete:
                if error != nil || isComplete { connection.cancel() } else { receive(connection, buffer: buffer, deadline: deadline) }
            }
        }
    }

    private func send(_ response: APIResponse, on connection: NWConnection) {
        if let stream = response.stream {
            connection.send(content: response.serialized, contentContext: .defaultMessage, isComplete: false,
                            completion: .contentProcessed { [weak self] error in
                                if error != nil { connection.cancel() } else { self?.register(connection, appID: stream.appID) }
                            })
            return
        }
        connection.send(content: response.serialized, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
