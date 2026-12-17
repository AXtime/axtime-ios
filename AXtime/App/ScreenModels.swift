// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Something a screen started (a live stream, mostly) that must end when the screen is closed.
@MainActor
protocol Stoppable: AnyObject {
    func stop()
}

/// The models of the screens on the navigation path, kept here rather than in the screens.
///
/// A screen's views can go away while the screen is still open: the camera covers it, and
/// folding or unfolding an iPhone Duo can build its views again. Had the screen stopped its
/// model then, the live stream would reconnect, the list reload and writes waiting in the outbox
/// be dropped. So a model lives as long as its route is on the path (plan D4), and is stopped
/// when the volunteer goes back past it or the path is replaced.
@MainActor
final class ScreenModels {
    private struct Key: Hashable {
        let route: Route
        let kind: ObjectIdentifier
    }

    private var models: [Key: AnyObject] = [:]

    /// The route's model of this type, made (and started, by `make`) the first time it's asked
    /// for. Nil when `make` can't make one yet (no server chosen).
    func model<M: AnyObject>(for route: Route, make: () -> M?) -> M? {
        let key = Key(route: route, kind: ObjectIdentifier(M.self))
        if let kept = models[key] as? M { return kept }
        guard let made = make() else { return nil }
        models[key] = made
        return made
    }

    /// Stops and forgets the route's model of this type, if any, while the screen stays open.
    func drop<M: AnyObject>(_ type: M.Type, for route: Route) {
        let key = Key(route: route, kind: ObjectIdentifier(M.self))
        let model = models.removeValue(forKey: key)
        (model as? Stoppable)?.stop()
    }

    /// Stops and forgets the models of routes no longer on the path.
    func keep(only path: [Route]) {
        let open = Set(path)
        for (key, model) in models where !open.contains(key.route) {
            models[key] = nil
            (model as? Stoppable)?.stop()
        }
    }

    /// How many models are kept, for tests.
    var count: Int { models.count }
}
