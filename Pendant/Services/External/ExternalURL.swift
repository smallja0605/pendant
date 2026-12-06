import Foundation

/// The `pendant://` links. They carry no token (a link ends up in histories and logs), so the only thing they can do is harmless:
/// show a page of an app that is already paired, and only when the user lets apps open their pages. Setting content stays with
/// the HTTP interface.
///
///     pendant://page/<app id>/<page id>
enum ExternalURL {
    enum Command: Equatable {
        case openPage(appID: String, pageID: String)
    }

    static func parse(_ url: URL) -> Command? {
        guard url.scheme?.lowercased() == "pendant", url.host?.lowercased() == "page" else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return .openPage(appID: parts[0], pageID: parts[1])
    }
}

extension ExternalAPIController {
    /// Handles a `pendant://` link. Returns whether it did something.
    @discardableResult
    func handle(url: URL, store: ExternalContentStore = .shared) -> Bool {
        guard case let .openPage(appID, pageID)? = ExternalURL.parse(url), store.page(appID, pageID) != nil else { return false }
        return openPage(appID: appID, pageID: pageID)
    }
}
