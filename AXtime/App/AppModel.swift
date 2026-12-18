// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Where the volunteer is in the app.
enum Route: Hashable {
    /// The club chooser, when the server hosts more than one club.
    case clubs
    case events(Club)
    case roles(Event)
    case coneCounter(Event)
    case carQueuer(Event)
    case tech(Event)
    case checkIn(Event)
    /// Sending event photos, and checking them for those who may.
    case eventPhotos(Event)

    /// The event a screen is about, nil for the club and event lists.
    var event: Event? {
        switch self {
        case .clubs, .events: nil
        case .roles(let e), .coneCounter(let e), .carQueuer(let e), .tech(let e), .checkIn(let e), .eventPhotos(let e): e
        }
    }

    /// A job's screen, which needs a sign-in (event photos may also be sent without one).
    var isSignedInScreen: Bool {
        switch self {
        case .coneCounter, .carQueuer, .tech, .checkIn: true
        case .clubs, .events, .roles, .eventPhotos: false
        }
    }

    /// Where connecting lands. The club chooser comes first when the server hosts several clubs
    /// (or none could be read), so Back always leads to it; with exactly one club it's skipped.
    /// An event (from a pasted or scanned link, or the demo's live event) opens its roles, with
    /// its club's events behind it; a link to a club (`/c/<club>`) opens that club's events, or
    /// the chooser if the server has no such club.
    static func landing(clubs: [Club], event: Event? = nil, clubShortName: String? = nil) -> [Route] {
        let root: [Route] = clubs.count == 1 ? [] : [.clubs]
        if let event {
            // A club missing from the list still leaves the chooser behind, never Connect.
            guard let club = clubs.first(where: { $0.id == event.clubId }) else { return [.clubs, .roles(event)] }
            return root + [.events(club), .roles(event)]
        }
        if let short = clubShortName {
            // A link to a club this server doesn't have (another server's link, a typo) stays
            // on the chooser rather than quietly opening a different club.
            guard let club = clubs.first(where: { $0.shortName.caseInsensitiveCompare(short) == .orderedSame })
            else { return [.clubs] }
            return root + [.events(club)]
        }
        if clubs.count == 1 { return [.events(clubs[0])] }
        return [.clubs]
    }

    /// The screen for a signed-in role, nil when this app has none.
    static func screen(for role: String, event: Event) -> Route? {
        switch role {
        case "cone_counter": .coneCounter(event)
        case "car_queuer": .carQueuer(event)
        case "tech_inspector": .tech(event)
        case "registrar", "worker_checkin": .checkIn(event)
        case "photographer": .eventPhotos(event)
        default: nil
        }
    }
}

/// The last role this device signed in as, so it can go straight back to that screen with no
/// network (a tech inspector out in the paddock whose app iOS closed). RM's session cookie is
/// kept by the system and lasts until the PIN expires.
struct SavedSession: Codable, Equatable, Sendable {
    var server: ServerAddress
    var version: String?
    var capabilities: [String]
    var event: Event
    var role: String
    var roleName: String
    var permissions: [String]
    /// The event's club uses photos.
    var photosEnabled: Bool?
    /// The server is a public demo.
    var publicDemo: Bool?

    static let key = "AXtimeLastSession"

    static func load(from defaults: UserDefaults = .standard) -> SavedSession? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SavedSession.self, from: $0) }
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    static func clear(in defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }
}

/// The app's state: which server it talks to and the navigation path.
@MainActor
@Observable
final class AppModel {
    var path: [Route] = [] {
        didSet { screens.keep(only: path) }
    }
    /// The models of the screens on the path, which outlive their views (`ScreenModels`).
    @ObservationIgnored let screens = ScreenModels()
    private(set) var server: ServerAddress?
    private(set) var client: RMClient?
    private(set) var serverVersion: String?
    private(set) var recent: [RecentServer]
    /// What this RM supports, from `GET /connect` (empty on an RM too old to have it).
    private(set) var capabilities: Set<String> = []
    /// This RM is a public demo (demo.axti.me): made-up data, and no photos.
    private(set) var isPublicDemo = false
    /// Shown on the sign-in screen after the demo started over and ended the sign-in.
    var demoNotice: String?
    /// The server's clubs, from `GET /clubs`, for the club chooser.
    private(set) var clubs: [Club] = []
    /// The club running the live event, from `GET /connect` (nil if none, or an older RM).
    private(set) var liveClubId: Int?
    /// The live event, and its page on live.axti.me once published (`GET /connect`), for the
    /// Results tab.
    private(set) var liveEvent: Event?
    private(set) var liveEventURL: URL?
    /// Clubs that use photos, from `GET /clubs`.
    private(set) var photoClubs: Set<Int> = []
    /// Photos on their way to this server. They keep going while the volunteer changes screens.
    private(set) var photoUploads: PhotoUploads?
    private(set) var photoImages: PhotoImages?
    /// What the signed-in role may do, from RM's sign-in answer.
    var permissions: Set<String> = []
    /// The role to go back to without the network, if any.
    private(set) var lastSession: SavedSession?

    @ObservationIgnored private let recentStore: RecentServers
    @ObservationIgnored private var demoWatch: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults

    init(recentStore: RecentServers = RecentServers(), defaults: UserDefaults = .standard) {
        self.recentStore = recentStore
        self.defaults = defaults
        self.recent = recentStore.load()
        self.lastSession = SavedSession.load(from: defaults)
    }

    /// After a PIN sign-in: remember it, then open the role's screen.
    func signedIn(event: Event, role: WorkerRole, permissions: Set<String>) {
        self.permissions = permissions
        photoUploads?.adopt(event)
        photoUploads?.signedIn()
        if let server {
            let session = SavedSession(
                server: server, version: serverVersion, capabilities: capabilities.sorted(), event: event,
                role: role.role, roleName: role.roleName, permissions: permissions.sorted(),
                photosEnabled: photoClubs.contains(event.clubId), publicDemo: isPublicDemo)
            session.save(to: defaults)
            lastSession = session
        }
        if let screen = Route.screen(for: role.role, event: event) { path.append(screen) }
    }

    /// Back to the last role's screen without asking the server anything, so it works with no
    /// Wi-Fi. If the sign-in has ended, the screen says so once it reaches RM.
    func resume(_ session: SavedSession) {
        use(session.server, client: RMClient(baseURL: session.server.baseURL))
        serverVersion = session.version
        capabilities = Set(session.capabilities)
        permissions = Set(session.permissions)
        photoClubs = session.photosEnabled == true ? [session.event.clubId] : []
        isPublicDemo = session.publicDemo == true
        // The club chooser reads them if Back leads there; these may be another server's.
        clubs = []
        liveClubId = nil
        liveEvent = nil
        liveEventURL = nil
        demoNotice = nil
        watchDemo()
        // Straight to the screen: the event and role pickers would ask RM, which may be out of
        // reach. Back from it leads to the connect screen.
        path = Route.screen(for: session.role, event: session.event).map { [$0] } ?? [.roles(session.event)]
    }

    /// This device's sign-in was swapped for one that only sends photos, or ended.
    func replacedSignIn(with permissions: Set<String>) {
        self.permissions = permissions
        // Sign-ins are per server: a job on another one still stands.
        if lastSession?.server == server { forgetSession() }
        photoUploads?.signedIn()
    }

    func forgetSession() {
        SavedSession.clear(in: defaults)
        lastSession = nil
    }

    /// Checks that an RM server answers at this address before using it, then goes on to the
    /// event (from a QR code or pasted link), the club chooser when it hosts several clubs, or
    /// the one club's events.
    func connect(to address: ServerAddress) async throws {
        let client = RMClient(baseURL: address.baseURL)
        let health: Health
        do {
            health = try await client.health()
        } catch RMError.server(let status, _, _) where status == 404 {
            throw RMError.unexpected("Something answered at \(address.display), but it isn’t AXti.me RM.")
        }
        guard health.status == "ok" else {
            throw RMError.unexpected("The server at \(address.display) isn’t ready (\(health.status)).")
        }
        // The server alone: the club or event a link pointed at only decides where this lands,
        // so a sign-in made from a link still counts as this server's when reached another way.
        use(address.serverOnly, client: client)
        self.serverVersion = health.version
        let info = try? await client.connectInfo()
        self.capabilities = Set(info?.capabilities ?? [])
        isPublicDemo = info?.isPublicDemo == true
        liveClubId = info?.liveEvent?.club?.id
        liveEvent = nil
        demoNotice = nil
        photoClubs = []
        // If the list can't be read, the club chooser says why and offers to try again.
        clubs = (try? await client.clubs()) ?? []
        if hasPhotos { usePhotoClubs(clubs) }
        recent = recentStore.remember(
            RecentServer(address: address, version: health.version, lastUsed: Date()))

        // The demo has one event that matters: straight to its roles.
        let eventId = address.eventId ?? (isPublicDemo ? info?.liveEvent?.id : nil)
        var event: Event?
        if let eventId { event = try? await client.event(id: eventId) }
        path = Route.landing(clubs: clubs, event: event, clubShortName: address.clubShortName)
        // For the Results tab, after landing so it doesn't hold that up.
        await readLiveEvent(info, known: event)
        watchDemo()
    }

    /// While on a public demo, notices when it starts over: that ends every sign-in and makes
    /// a new event, so the app goes back to the new event's roles instead of leaving a screen
    /// that only says the sign-in ended.
    private func watchDemo() {
        demoWatch?.cancel()
        guard isPublicDemo else { return }
        demoWatch = Task { [weak self] in
            while !Task.isCancelled {
                // At once too: a resumed sign-in may be from before the demo started over.
                // Nothing to check (and no internet calls) once back on the Connect screen.
                if let self, let client = self.client, let seen = self.path.last,
                   let info = try? await client.connectInfo(), let signedIn = try? await client.isSignedIn() {
                    await self.demoChecked(info, signedIn: signedIn, seen: seen, client: client)
                }
                try? await Task.sleep(for: PublicDemo.checkEvery)
            }
        }
    }

    /// What one check of the demo found. `seen` is the screen that was open when the check
    /// asked RM: if the person has moved on since (signed in, left), the answers are stale.
    func demoChecked(_ info: ConnectInfo, signedIn: Bool, seen: Route, client: some EventReader) async {
        let server = self.server
        guard isPublicDemo, path.last == seen, let live = info.liveEvent?.id, let shown = seen.event else { return }
        // A new event, or a job's screen whose sign-in is gone (the demo may keep the event's id).
        let startedOver = shown.id != live || (seen.isSignedInScreen && !signedIn)
        guard startedOver, let event = try? await client.event(id: live) else { return }
        // After a resume the clubs were never read; Back from the roles should lead to the
        // demo club's events, not a chooser with one club in it.
        if clubs.isEmpty { try? await reloadClubs() }
        guard isPublicDemo, self.server == server, path.last == seen else { return }
        if lastSession?.server == server { forgetSession() }
        permissions = []
        liveEvent = event
        demoNotice = seen.isSignedInScreen
            ? "The demo started over, which signed you out. Tap a job to sign in again."
            : "The demo started over with a new event."
        path = Route.landing(clubs: clubs, event: event)
    }

    private func use(_ address: ServerAddress, client: RMClient) {
        if photoUploads == nil || client.baseURL != self.client?.baseURL {
            photoUploads?.stop()
            let images = PhotoImages(
                fetch: { try await client.photoData(id: $0, copy: $1) },
                directory: PhotoImages.directory(for: client.baseURL))
            let uploads = PhotoUploads(
                sender: client, directory: PhotoUploads.directory(for: client.baseURL))
            uploads.onShown = { [weak uploads] item in
                guard let uploads, let id = item.photoId else { return }
                for copy in PhotoCopy.small {
                    images.keep(uploads.file(item, copy), as: id, copy, eventId: item.eventId)
                }
            }
            photoImages = images
            photoUploads = uploads
        }
        server = address
        self.client = client
        // Photos from before the app was closed.
        photoUploads?.start()
    }

    /// Reads the server's clubs again, for the club chooser. Throws so it can say why not.
    func reloadClubs() async throws {
        guard let client else { return }
        let server = self.server
        let list = try await client.clubs()
        // Another server may have been picked meanwhile.
        guard self.server == server else { return }
        clubs = list
        let info = try? await client.connectInfo()
        guard self.server == server else { return }
        liveClubId = info?.liveEvent?.club?.id
        // RM may be timing another event by now.
        if let info { await readLiveEvent(info, known: nil) }
        if hasPhotos { usePhotoClubs(list) }
    }

    /// A public demo refuses uploads, so the app shows no photos there at all.
    private var hasPhotos: Bool {
        !isPublicDemo && !capabilities.isDisjoint(with: ["car-photos", "event-photos"])
    }

    /// Asks which clubs use photos: an admin may turn them on during the event.
    func refreshPhotoClubs() async {
        guard hasPhotos, let client, let clubs = try? await client.clubs() else { return }
        usePhotoClubs(clubs)
    }

    private func usePhotoClubs(_ clubs: [Club]) {
        photoClubs = Set(clubs.filter { $0.photosEnabled == true }.map(\.id))
        // For the next start without a network.
        if var session = lastSession, session.server == server {
            session.photosEnabled = photoClubs.contains(session.event.clubId)
            if session != lastSession {
                session.save(to: defaults)
                lastSession = session
            }
        }
    }

    /// This RM has car photos and the event's club uses them.
    func hasCarPhotos(_ event: Event) -> Bool {
        !isPublicDemo && capabilities.contains("car-photos") && photoClubs.contains(event.clubId)
    }

    /// This RM takes event photos and the event's club uses them.
    func hasEventPhotos(_ event: Event) -> Bool {
        !isPublicDemo && capabilities.contains("event-photos") && photoClubs.contains(event.clubId)
    }

    /// Signed in to this event with a role that approves photos.
    func mayReviewPhotos(_ event: Event) -> Bool {
        guard let session = lastSession, session.server == server, session.event.id == event.id else { return false }
        return session.permissions.contains("photos.moderate")
    }

    /// Car photos for a role's screen; nil before a server is chosen.
    func carPhotos(for event: Event, canEdit: Bool) -> CarPhotos? {
        guard let client, let photoUploads, let photoImages else { return nil }
        return CarPhotos(
            event: event, canEdit: canEdit, uploads: photoUploads, images: photoImages,
            remove: { try await client.deletePhoto(id: $0) })
    }

    /// The event a screen follows announcements of, nil on an RM too old to have them.
    func announcements(of event: Event) -> Int? {
        capabilities.contains("announcements") ? event.id : nil
    }

    /// The entry-code lookup when this RM has entry codes, else nil (scanning stays hidden).
    var entryCodes: EntryCodeLookup? {
        capabilities.contains("entry-codes") ? client : nil
    }

    /// The event RM is timing now and its live.axti.me page, from `/connect`.
    private func readLiveEvent(_ info: ConnectInfo?, known: Event?) async {
        let server = self.server
        liveEventURL = info?.liveEvent?.liveSync?.url
        guard let id = info?.liveEvent?.id else {
            liveEvent = nil
            return
        }
        if known?.id == id {
            liveEvent = known
        } else if liveEvent?.id != id, let client {
            let event = try? await client.event(id: id)
            guard self.server == server else { return }
            liveEvent = event
        }
    }

    /// The event the Results tab shows from this RM, over the club's Wi-Fi: the event of the
    /// screen open on the Event day tab, else the event RM is timing now. Nil back on the Connect
    /// screen, or on an RM too old for the results stream; the tab then reads live.axti.me only.
    var localResults: LocalResultsEvent? {
        guard let client, !path.isEmpty else { return nil }
        // An RM that doesn't say it has the stream (an older one, or `/connect` unread) has none.
        guard capabilities.contains("streams:results") else { return nil }
        guard let event = path.reversed().lazy.compactMap(\.event).first ?? liveEvent else { return nil }
        return LocalResultsEvent(
            event: event, serverURL: client.baseURL,
            clubName: clubs.first { $0.id == event.clubId }?.name ?? "",
            liveURL: event.id == liveEvent?.id ? liveEventURL : nil,
            hasAnnouncements: announcements(of: event) != nil)
    }

    func forget(_ server: RecentServer) {
        recent = recentStore.forget(server)
    }
}

/// An event's results from its RM on the club's Wi-Fi (the Results tab's "At this event").
struct LocalResultsEvent: Hashable, Sendable {
    let event: Event
    let serverURL: URL
    let clubName: String
    /// The event's page on live.axti.me, when RM said it's published there.
    let liveURL: URL?
    /// This RM has announcements.
    var hasAnnouncements = false

    /// Which RM and event, whatever else changed (a renamed event is still the same one).
    var key: String { "\(serverURL.absoluteString)#\(event.id)" }

    // The same event whatever else changed, so the picked row stays picked as details arrive.
    static func == (a: Self, b: Self) -> Bool { a.key == b.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}
