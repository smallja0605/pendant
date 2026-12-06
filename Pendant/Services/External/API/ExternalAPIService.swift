import Foundation

/// Owns the local server and its router. The authenticator (token → app) is given when it starts, so the same service serves the
/// debug start now and the paired apps of the settings page later.
@MainActor
final class ExternalAPIService {
    static let shared = ExternalAPIService()

    private var server: ExternalAPIServer?
    private var store: ExternalContentStore?
    private(set) var router: ExternalAPIRouter?

    var port: UInt16? { server?.port }
    var isRunning: Bool { server?.isRunning == true }

    /// Starts (or restarts) the server. Returns the port it listens on, nil if it could not start.
    @discardableResult
    func start(port: UInt16 = ExternalAPIServer.defaultPort, store: ExternalContentStore = .shared,
               authenticate: @escaping (String) -> String?, originAllowed: @escaping (String) -> Bool = { _ in false },
               pair: @escaping (String, [String]) async -> ExternalAPIRouter.PairingOutcome = { _, _ in .denied },
               openPage: @escaping (String, String) -> Bool = { _, _ in false }) -> UInt16? {
        stop()
        let router = ExternalAPIRouter(store: store, authenticate: authenticate, originAllowed: originAllowed, pair: pair,
                                       openPage: openPage)
        let server = ExternalAPIServer { request in await router.handleAsync(request) }
        guard let bound = server.start(port: port) else { return nil }
        store.eventSink = { [weak server] event in server?.publish(appID: event.appID, data: event.sse) }
        store.removedSink = { [weak server] appID in server?.closeStreams(appID: appID) }
        self.store = store
        self.router = router
        self.server = server
        return bound
    }

    func stop() {
        store?.eventSink = nil
        store?.removedSink = nil
        store = nil
        server?.stop()
        server = nil
        router = nil
    }
}
