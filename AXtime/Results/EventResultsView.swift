// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// One event's results, as RM's results pages show them: Overall, PAX, Class and the runs as they
/// come in. Live while the screen is open; a saved copy when there's no connection. They come
/// from live.axti.me, or at the event from its own RM over the club's Wi-Fi (`LocalEventModel`),
/// and the screen says which.
struct EventResultsView: View {
    private let clubName: String
    /// Shown while the event loads.
    private let loadingTitle: String
    @State private var model: any EventResultsSource
    @State private var view: ResultsView = .overall
    /// On day 2 or later of a multi-day event: this day's own results instead of the combined.
    @State private var dayOnly = false
    /// Followed cars' new and changed runs, and the one shown in the banner.
    @State private var watch = FollowWatch()
    @State private var notice: FollowNotice?
    @State private var noticeTask: Task<Void, Never>?
    private let follows = FollowedCars.shared
    /// The class group shown, "" for every class.
    @State private var group = ""
    @State private var search = ""
    @State private var selected: ResultDriver?
    /// The photos screen is open (A8), and the car it shows (nil for every photo).
    @State private var photosShown = false
    @State private var photosCar: Int?
    /// "Photos of this car" was tapped in the driver's sheet: opened once the sheet is gone.
    @State private var pendingPhotosCar: Int?
    @State private var announcementsShown = false
    /// The list's width, which picks how much every row shows.
    @State private var listWidth: Double = 0
    /// Drivers whose own times changed, places that moved, and new or changed runs: they glow
    /// for a moment as they come in.
    @State private var driverLights = Highlights<Int>()
    @State private var placeLights = Highlights<Int>()
    @State private var runLights = Highlights<Int>()
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Short (iPhone Duo closed in landscape): the top times wait for a taller screen, so rows show.
    @Environment(\.verticalSizeClass) private var heightClass

    init(link: EventLink) {
        clubName = link.clubName
        loadingTitle = link.title
        _model = State(initialValue: LiveEventModel(clubURL: link.clubURL, pathId: link.pathId))
    }

    /// The event from its RM on the club's Wi-Fi.
    init(local: LocalResultsEvent) {
        clubName = local.clubName
        loadingTitle = local.event.name
        _model = State(initialValue: LocalEventModel(
            event: local.event, serverURL: local.serverURL, reader: RMClient(baseURL: local.serverURL),
            realtime: SocketIOClient(baseURL: local.serverURL), liveURL: local.liveURL,
            hasAnnouncements: local.hasAnnouncements))
    }

    private var liveModel: LiveEventModel? { model as? LiveEventModel }
    private var localModel: LocalEventModel? { model as? LocalEventModel }

    var body: some View {
        withLights.toolbar {
            if liveModel != nil, !model.photos.isEmpty {
                Button {
                    showPhotos(car: nil)
                } label: {
                    Label("Photos (\(model.photos.count))", systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier("eventPhotos")
            }
        }
        .navigationDestination(isPresented: $photosShown) {
            if let liveModel {
                EventPhotosGalleryView(model: liveModel, clubURL: liveModel.clubURL, car: photosCar)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let notice {
                FollowBanner(notice: notice, driver: model.driver(notice.run.participantId), combined: combined) {
                    selected = model.driver(notice.run.participantId)
                    self.notice = nil
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .announcements(model.announcements, listButton: false)
        .sheet(isPresented: $announcementsShown) { AnnouncementsList(feed: model.announcements) }
        .animation(.snappy, value: notice)
        .sensoryFeedback(.success, trigger: notice?.id) { _, new in new != nil }
        .onChange(of: model.runs, initial: true) { _, runs in look(at: runs) }
        .onChange(of: followed) { _, _ in look(at: model.runs) }
        .onChange(of: localModel?.liveFollowKey, initial: true) { _, live in
            // The same cars stay followed on live.axti.me's copy, for when RM is out of reach.
            if let live { follows.share(model.followKey, with: live) }
        }
        .onChange(of: model.isLive) { _, live in
            if live { look(at: model.runs) } else { watch = FollowWatch() }
        }
        .onChange(of: model.liveSessions) { _, _ in
            // Following the server again, even after a drop too short to show: what changed
            // meanwhile isn't news, so start watching again.
            watch = FollowWatch()
            look(at: model.runs)
        }
        .onAppear { model.attach() }
        .onDisappear { model.detach() }
    }

    /// The list, with the changes that glow as they come in.
    private var withLights: some View {
        list
            .onChange(of: driverChanges, initial: true) { _, now in driverLights.update(now) }
            .onChange(of: PlacesShown(list: listShown, places: places), initial: true) { before, now in
                // Another list's places differ, but nothing happened.
                if before.list != now.list { placeLights.restart(from: now.places) } else { placeLights.update(now.places) }
            }
            .onChange(of: model.runs, initial: true) { before, runs in
                // Older runs read page by page aren't news: only those newer than any seen before.
                let newest = before.compactMap(\.finishedAt).max() ?? 0
                runLights.update(
                    Dictionary(runs.map { ($0.id, $0.hashValue) }, uniquingKeysWith: { a, _ in a }),
                    quiet: Set(runs.filter { ($0.finishedAt ?? 0) <= newest }.map(\.id)))
            }
    }

    private var list: some View {
        List {
            Section {
                header
                if let localModel { LocalSourceRows(model: localModel, clubName: clubName) }
                announcementsRow
                if model.combinedDay >= 2 {
                    // Day 2 and later open on the combined results, as on live.axti.me.
                    Picker("Which results", selection: $dayOnly) {
                        Text("Combined").tag(false)
                        Text("Day \(model.combinedDay) only").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                }
                Picker("Results", selection: $view) {
                    // The combined results have no runs of their own.
                    ForEach(combined ? [.overall, .pax, .class] : ResultsView.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                if view == .class {
                    Picker("Class", selection: $group) {
                        Text("All classes").tag("")
                        ForEach(groups, id: \.self) { Text($0).tag($0) }
                    }
                }
            }

            if !followed.isEmpty {
                Section("Following") {
                    if combined {
                        ForEach(followedCombinedRows) { row in combinedButton(row, places: false) }
                    } else {
                        ForEach(followedRows) { row in rowButton(row, places: false) }
                    }
                }
            }

            if let days = model.event.multiDay, let liveModel {
                DayLinks(days: days, clubURL: liveModel.clubURL, clubName: clubName)
            }

            if combined {
                combinedList
            } else {
                dayList
            }
        }
        .listStyle(.insetGrouped)
        .onChange(of: combined) { _, isCombined in
            if isCombined, view == .runs { view = .overall }
            // The two lists can have different classes (drivers who didn't come back).
            if !group.isEmpty, !groups.contains(group) { group = "" }
        }
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { listWidth = $0 }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, number or class")
        .overlay { overlay }
        .navigationTitle(model.status == .ready ? model.event.title : loadingTitle)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.reload() }
        .sheet(item: $selected, onDismiss: {
            // Pushing while the sheet is still going away can be lost, so it waits for this.
            if let car = pendingPhotosCar {
                pendingPhotosCar = nil
                showPhotos(car: car)
            }
        }) { driver in
            DriverResultsSheet(driver: driver, model: model) { car in
                pendingPhotosCar = car
                selected = nil
            }
        }

    }

    private var followed: Set<Int> { follows.followed(in: model.followKey) }

    /// The followed drivers, by their overall or PAX place as the list below shows.
    private var followedRows: [ResultRow] {
        let ids = followed
        return ResultsBoard.rows(model.drivers.filter { ids.contains($0.id) }, view: view == .pax ? .pax : .overall)
    }

    private var followedCombinedRows: [CombinedRow] {
        let ids = followed
        return ResultsBoard.combinedRows(
            today: model.drivers.filter { ids.contains($0.id) }, notBack: [], day: model.combinedDay,
            view: view == .pax ? .pax : .overall)
    }

    /// A followed car finished or its run changed: a banner for a few seconds, the newest wins.
    /// Only while live: a saved copy or one being read again holds nothing new to announce.
    private func look(at runs: [ResultRun]) {
        guard model.isLive, let latest = watch.look(at: runs, following: followed).last else { return }
        notice = latest
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            if notice?.id == latest.id { notice = nil }
        }
    }

    /// Showing the combined results of a multi-day event.
    private var combined: Bool { model.combinedDay >= 2 && !dayOnly }

    private var groups: [String] {
        combined
            ? ResultsBoard.combinedClassGroups(today: model.drivers, notBack: model.notBack)
            : ResultsBoard.classGroups(model.drivers)
    }

    /// One day's results (a one-day event, or "Day 2 only").
    @ViewBuilder private var dayList: some View {
        switch view {
        case .runs:
            runsList
        case .class where group.isEmpty && search.isEmpty:
            ForEach(groups, id: \.self) { g in
                let rows = ResultsBoard.rows(model.drivers, view: .class, group: g)
                Section(g) {
                    ForEach(rows) { row in rowButton(row) }
                }
            }
        default:
            Section {
                ForEach(rows) { row in rowButton(row) }
            }
        }
    }

    @ViewBuilder private var combinedList: some View {
        if view == .class, group.isEmpty, search.isEmpty {
            ForEach(groups, id: \.self) { g in
                Section(g) {
                    ForEach(combinedRows(group: g)) { row in combinedButton(row) }
                }
            }
        } else {
            Section {
                ForEach(shownCombinedRows) { row in combinedButton(row) }
            } footer: {
                if let rule = model.event.multiDay?.missingDayRule { Text(rule) }
            }
        }
    }

    private func combinedRows(group: String) -> [CombinedRow] {
        ResultsBoard.combinedRows(
            today: model.drivers, notBack: model.notBack, day: model.combinedDay, view: view, group: group)
    }

    private var shownCombinedRows: [CombinedRow] {
        let all = view == .class && group.isEmpty ? groups.flatMap { combinedRows(group: $0) } : combinedRows(group: group)
        return all.filter { ResultsBoard.matches($0.driver, search) }
    }

    /// A driver who drove today opens their sheet; one who didn't come back, the day they drove.
    /// `places`: false in Following, whose places may be another list's than the one tracked.
    private func combinedButton(_ row: CombinedRow, places: Bool = true) -> some View {
        combinedLabelButton(row, places: places).highlightedRow(driverLights.lit.contains(row.driver.id))
    }

    @ViewBuilder private func combinedLabelButton(_ row: CombinedRow, places: Bool) -> some View {
        let layout = ResultsRowLayout.forList(width: listWidth, largeText: typeSize.isAccessibilitySize)
        let label = CombinedRowView(
            row: row, runGroup: row.cameBack ? model.runGroup(row.driver.runGroupId) : nil,
            showsClass: view != .class || !group.isEmpty, layout: layout,
            placeLit: places && placeLights.lit.contains(row.driver.id))
        if row.cameBack {
            Button { selected = row.driver } label: { label }.foregroundStyle(.primary)
        } else if let pathId = row.driver.lastDayPathId, let liveModel {
            NavigationLink(value: ResultsRoute.event(EventLink(
                clubURL: liveModel.clubURL, clubName: clubName, pathId: pathId, title: "Day \(row.lastDay)"))) { label }
        } else {
            label
        }
    }

    private func showPhotos(car: Int?) {
        photosCar = car
        photosShown = true
    }

    private var rows: [ResultRow] { ResultsBoard.search(allRows, search) }

    /// Which list the places belong to: when it changes, so do they all.
    private var listShown: [String] { [view.title, group, "\(dayOnly)", "\(combined)"] }

    /// What a driver's row shows of their own: a change here is theirs, not a shift in places.
    private var driverChanges: [Int: Int] {
        Dictionary(model.drivers.map { d in
            var h = Hasher()
            for value in [d.bestMs, d.bestPaxMs, d.totalRuns, d.countedRuns, d.totalCones, d.combinedMs, d.combinedPaxMs] { h.combine(value) }
            h.combine(d.carNumber)
            h.combine(d.className)
            return (d.id, h.finalize())
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Every place in the list shown, whatever the search leaves.
    private var places: [Int: Int] {
        guard view != .runs else { return [:] }
        let pairs: [(Int, Int)]
        if combined {
            let all = view == .class && group.isEmpty ? groups.flatMap { combinedRows(group: $0) } : combinedRows(group: group)
            pairs = all.map { ($0.driver.id, $0.rank) }
        } else {
            pairs = allRows.map { ($0.driver.id, $0.rank) }
        }
        return Dictionary(pairs, uniquingKeysWith: { a, _ in a })
    }

    private var allRows: [ResultRow] {
        let all: [ResultRow]
        if view == .class {
            // Searching with every class picked: one list, ranked within each driver's class.
            all = group.isEmpty
                ? groups.flatMap { ResultsBoard.rows(model.drivers, view: .class, group: $0) }
                : ResultsBoard.rows(model.drivers, view: .class, group: group)
        } else {
            all = ResultsBoard.rows(model.drivers, view: view)
        }
        return all
    }

    /// The day's announcements, also those closed or past their time.
    @ViewBuilder private var announcementsRow: some View {
        let count = model.announcements.recent(at: Date()).count
        if count > 0 {
            Button { announcementsShown = true } label: {
                Label("Announcements (\(count))", systemImage: "megaphone").labelStyle(.tight)
            }
            .accessibilityIdentifier("announcementsRow")
        }
    }

    @ViewBuilder private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !clubName.isEmpty {
                Text(clubName).font(.subheadline.bold()).foregroundStyle(.secondary)
            }
            if !model.event.subtitle.isEmpty {
                Text(model.event.subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            if let group = model.runGroupOnCourse() {
                HStack(spacing: 6) {
                    Circle().fill(Color(hex: group.color)).frame(width: 10, height: 10)
                    Text("\(group.name) on course")
                }
                .font(.subheadline.bold())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("groupOnCourse")
            }
            if localModel != nil {
                // Said in the rows below, which can hold a link.
            } else if let since = model.offlineSince {
                ResultsOfflineNote(text: "Can’t reach live.axti.me. \(since.savedText).")
            } else if model.isLive {
                Label("Live from live.axti.me", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            }
            if heightClass != .compact { TopTimes(model: model) }
        }
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var overlay: some View {
        switch model.status {
        case .loading:
            ProgressView()
        case .gone:
            ContentUnavailableView(
                "Not on live any more", systemImage: "eye.slash",
                description: Text("The club took this event off live.axti.me."))
        case .failed(let message) where localModel != nil:
            ContentUnavailableView {
                Label("Can’t load results", systemImage: "wifi.slash")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await model.reload() } }
                if let link = localModel?.liveLink(clubName: clubName) {
                    NavigationLink("See it on live.axti.me", value: ResultsRoute.event(link))
                }
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Can’t load results", systemImage: "wifi.slash")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await model.reload() } }
            }
        case .ready:
            if model.drivers.isEmpty && !(combined && !model.notBack.isEmpty) {
                ContentUnavailableView("No drivers yet", systemImage: "car", description: Text("Results show here as cars run."))
            } else if !search.isEmpty && view != .runs && (combined ? shownCombinedRows.isEmpty : rows.isEmpty) {
                ContentUnavailableView.search(text: search)
            }
        }
    }

    private func rowButton(_ row: ResultRow, places: Bool = true) -> some View {
        Button {
            selected = row.driver
        } label: {
            ResultRowView(
                row: row, runGroup: model.runGroup(row.driver.runGroupId), showsClass: view != .class || !group.isEmpty,
                layout: ResultsRowLayout.forList(width: listWidth, largeText: typeSize.isAccessibilitySize),
                placeLit: places && placeLights.lit.contains(row.id))
        }
        .foregroundStyle(.primary)
        .highlightedRow(driverLights.lit.contains(row.id))
    }

    @ViewBuilder private var runsList: some View {
        let runs = ResultsBoard.recentRuns(model.runs).filter { run in
            guard !search.isEmpty, let d = model.driver(run.participantId) else { return search.isEmpty }
            return !ResultsBoard.search([ResultRow(driver: d, rank: 0, timeMs: 0, gapMs: 0, gapPrevMs: 0)], search).isEmpty
        }
        Section {
            if runs.isEmpty {
                Text("No runs yet.").foregroundStyle(.secondary)
            }
            ForEach(runs) { run in
                Button {
                    selected = model.driver(run.participantId)
                } label: {
                    RunRowView(run: run, driver: model.driver(run.participantId))
                }
                .foregroundStyle(.primary)
                .highlightedRow(runLights.lit.contains(run.id))
            }
        } footer: {
            Text("Newest first.")
        }
    }
}

/// The places in the list shown, and which list that is.
private struct PlacesShown: Equatable {
    let list: [String]
    let places: [Int: Int]
}

/// A place in a results list: place, car number and class, driver and car, time and gaps. Where
/// the list has room (iPad, iPhone Duo open) it's one line with the raw and PAX times side by
/// side, and with more room the runs and cones too, as RM's results sheet has them.
struct ResultRowView: View {
    let row: ResultRow
    let runGroup: LiveRunGroup?
    var showsClass = true
    /// Picked for the whole list (`ResultsRowLayout.forList`), so all its rows match.
    var layout: ResultsRowLayout = .narrow
    /// The place just changed: it glows for a moment.
    var placeLit = false

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            switch layout {
            case .narrow: narrow
            case .compact: wide(gap: false, full: false)
            case .medium: wide(gap: true, full: false)
            case .full: wide(gap: true, full: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var narrow: some View {
        AdaptiveRow(alignment: .firstTextBaseline, spacing: 12) {
            // At the accessibility sizes the place sits beside the car number, over the name.
            if !typeSize.isAccessibilitySize { rank }
            VStack(alignment: .leading, spacing: 2) {
                if typeSize.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) { rank; carAndClass }
                        VStack(alignment: .leading, spacing: 2) { rank; carAndClass }
                    }
                } else {
                    carAndClass
                }
                Text(row.driver.name)
                if !row.driver.car.isEmpty {
                    Text(row.driver.car).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(row.timeMs > 0 ? ResultsBoard.time(row.timeMs) : "No time")
                    .font(.body.monospacedDigit().weight(.semibold))
                    .foregroundStyle(row.timeMs > 0 ? HierarchicalShapeStyle.primary : .secondary)
                if row.gapMs > 0 {
                    Text(ResultsBoard.gap(row.gapMs)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func wide(gap: Bool, full: Bool) -> some View {
        let d = row.driver
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            rank
            // Sized to the text, never cut off; the list's width decides the layout.
            carAndClass.fixedSize().frame(minWidth: 80, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).lineLimit(1)
                if !d.car.isEmpty {
                    Text(d.car).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(minWidth: 110, maxWidth: .infinity, alignment: .leading)
            // The time this list ranks on is the bold one.
            stat("Raw", ResultsBoard.time(d.bestMs), bold: row.timeMs > 0 && row.timeMs == d.bestMs)
            stat("PAX", ResultsBoard.time(d.bestPaxMs), bold: row.timeMs > 0 && row.timeMs == d.bestPaxMs)
            if full {
                stat("Runs", "\(d.countedRuns)")
                stat("Cones", "\(d.totalCones)")
            }
            if gap { stat("Gap", ResultsBoard.gap(row.gapMs)) }
        }
    }

    private var rank: some View {
        Text(row.rank > 0 ? "\(row.rank)" : "–")
            .font(.headline.monospacedDigit())
            .frame(minWidth: 28, alignment: .trailing)
            .highlighted(placeLit)
    }

    private var carAndClass: some View {
        HStack(spacing: 6) {
            Text("#\(row.driver.carNumber)").font(.headline).fixedSize()
            if showsClass { Text(row.driver.className).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            if let runGroup, !runGroup.color.isEmpty {
                Circle().fill(Color(hex: runGroup.color)).frame(width: 8, height: 8)
                    .accessibilityLabel(runGroup.name)
            }
        }
    }

    /// A number with its name under it, so wide rows need no header line.
    private func stat(_ label: String, _ value: String, bold: Bool = false) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(value.isEmpty ? "–" : value)
                .font(bold ? .body.monospacedDigit().weight(.semibold) : .body.monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .fixedSize()
        .frame(minWidth: 64, alignment: .trailing)
    }
}

/// A finished run in the Runs list.
struct RunRowView: View {
    let run: ResultRun
    let driver: ResultDriver?

    var body: some View {
        AdaptiveRow(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("#\(driver?.carNumber ?? "?")").font(.headline)
                    Text(driver?.className ?? "").font(.subheadline).foregroundStyle(.secondary)
                }
                Text(driver?.name ?? "").font(.subheadline)
                Text("Run \(run.driverRunNumber)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            RunTimeView(run: run)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A run's time with its cones or penalty, and its total.
struct RunTimeView: View {
    let run: ResultRun

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 4) {
                Text(ResultsBoard.time(run.rawMs)).monospacedDigit()
                let penalty = ResultsBoard.penalty(run)
                if !penalty.isEmpty {
                    Text(penalty).font(.subheadline.bold()).foregroundStyle(run.penalty.isEmpty ? Color.orange : Color.red)
                }
                if run.timeOffBestMs > 0 {
                    Image(systemName: "arrow.up.circle.fill").foregroundStyle(.green)
                        .accessibilityLabel("Improved")
                }
            }
            if run.penalty.isEmpty, run.cones > 0 {
                Text("= \(ResultsBoard.time(run.totalMs))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

/// Fastest times of the day, when RM sent them.
struct TopTimes: View {
    let model: any EventResultsSource
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Item: Hashable {
        let label: String
        let who: String
        let ms: Int
    }

    var body: some View {
        let items = entries
        if !items.isEmpty {
            let stack = VStack(alignment: .leading, spacing: 4) { ForEach(items, id: \.label) { tile($0) } }
            Group {
                // Outside ViewThatFits at the accessibility sizes: in it, long names were cut off
                // rather than wrapped.
                if typeSize.isAccessibilitySize {
                    stack
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { ForEach(items, id: \.label) { tile($0) } }
                        stack
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private var entries: [Item] {
        guard let stats = model.stats else { return [] }
        let all: [(String, EventStats.Entry?)] = [("TTOD", stats.ttod), ("PAX", stats.pax), ("Ladies", stats.womens)]
        return all.compactMap { label, entry in
            guard let entry, let ms = entry.ms, ms > 0, let d = model.driver(entry.participantId) else { return nil }
            return Item(label: label, who: "#\(d.carNumber) \(d.name)", ms: ms)
        }
    }

    private func tile(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.label).font(.caption.bold()).foregroundStyle(.secondary)
            Text(ResultsBoard.time(item.ms)).font(.subheadline.monospacedDigit().weight(.semibold))
            Text(item.who).font(.caption).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A driver's runs and places, from a tap on their row.
struct DriverResultsSheet: View {
    let driver: ResultDriver
    let model: any EventResultsSource
    /// Opens the photos of this car.
    var onShowPhotos: (Int) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // The driver as the model has them now, so the sheet follows live changes.
        let d = model.driver(driver.id) ?? driver
        let runs = ResultsBoard.runs(of: d.id, in: model.runs)
        let photos = LivePhotos.of(car: d.id, in: model.photos)
        NavigationStack {
            List {
                if let carPhoto = LivePhotos.carPhoto(of: d.id, in: model.photos) {
                    Section {
                        // The small copy first: it's quick on weak Wi-Fi, and the large one sharpens it.
                        AsyncImage(url: carPhoto.url) { image in
                            image.resizable().scaledToFit()
                        } placeholder: {
                            AsyncImage(url: carPhoto.thumbUrl) { thumb in
                                thumb.resizable().scaledToFit()
                            } placeholder: {
                                Color(.secondarySystemBackground)
                                    .aspectRatio(carPhoto.aspectRatio, contentMode: .fit)
                                    .overlay { ProgressView() }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .listRowInsets(EdgeInsets())
                        .accessibilityLabel("Car photo")
                    }
                }
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(d.name).font(.title3.bold())
                        Text([d.className, d.car].filter { !$0.isEmpty }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                        if let g = model.runGroup(d.runGroupId) {
                            Label(g.name, systemImage: "circle.fill")
                                .labelStyle(.tight)
                                .foregroundStyle(Color(hex: g.color))
                                .font(.subheadline)
                        }
                    }
                }
                Section {
                    let following = FollowedCars.shared.isFollowing(d.id, in: model.followKey)
                    Button {
                        FollowedCars.shared.toggle(d.id, in: model.followKey)
                    } label: {
                        Label(following ? "Following #\(d.carNumber)" : "Follow #\(d.carNumber)",
                              systemImage: following ? "bell.fill" : "bell")
                    }
                    .accessibilityIdentifier("followCar")
                } footer: {
                    Text("While these results are open, this \(UIDevice.current.model) shows each of the car’s runs as it finishes.")
                }
                if !photos.isEmpty {
                    Section {
                        Button {
                            onShowPhotos(d.id)
                        } label: {
                            Label("Photos of this car (\(photos.count))", systemImage: "photo.on.rectangle")
                        }
                    }
                }
                if d.dayBestMs.count >= 2 {
                    CombinedPlaces(driver: d)
                }
                Section(d.dayBestMs.count >= 2 ? "Places on day \(d.dayBestMs.count)" : "Places") {
                    place("Overall", d.rankOverall, d.bestMs, d.diffOverallMs)
                    if !d.isFun { place("PAX", d.rankPax, d.bestPaxMs, d.diffPaxMs) }
                    place("Class", d.rankClass, d.paxClass.isEmpty ? d.bestMs : d.bestPaxMs, d.diffClassMs)
                }
                Section("Runs") {
                    if runs.isEmpty { Text("No runs yet.").foregroundStyle(.secondary) }
                    ForEach(runs) { run in
                        AdaptiveRow(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Run \(run.driverRunNumber)")
                                let cones = ResultsBoard.coneDetail(run)
                                if !cones.isEmpty { Text(cones).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer(minLength: 0)
                            RunTimeView(run: run)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .navigationTitle("#\(d.carNumber)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func place(_ label: String, _ rank: Int, _ ms: Int, _ gap: Int) -> some View {
        LabeledContent(label) {
            HStack(spacing: 8) {
                Text(rank > 0 ? ordinal(rank) : "–").bold()
                Text(ResultsBoard.time(ms)).monospacedDigit()
                if gap > 0 { Text(ResultsBoard.gap(gap)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
    }

}

/// Where local results come from, and what to do when the event's RM can't be reached: the last
/// results stay, and live.axti.me's copy is a tap away once the club publishes it there.
struct LocalSourceRows: View {
    let model: LocalEventModel
    let clubName: String

    var body: some View {
        Group {
            if let since = model.offlineSince {
                ResultsOfflineNote(text: "Can’t reach the event’s timing. \(since.savedText).")
                if let link = model.liveLink(clubName: clubName) {
                    NavigationLink(value: ResultsRoute.event(link)) {
                        Label("See it on live.axti.me", systemImage: "globe")
                    }
                }
            } else {
                Label(model.isLive ? "Live from the event’s timing" : "From the event’s timing",
                      systemImage: "antenna.radiowaves.left.and.right")
                    .font(.subheadline)
                    .foregroundStyle(model.isLive ? .green : .secondary)
                    .accessibilityHint("Straight from the timing computer on the event’s Wi-Fi, no internet needed.")
            }
            if let problem = model.problem {
                Text(problem).font(.caption).foregroundStyle(.secondary)
            }
        }
        .listRowSeparator(.hidden)
    }
}

/// The other days of a multi-day event, each opening its own results.
struct DayLinks: View {
    let days: LiveMultiDay
    let clubURL: URL
    let clubName: String

    var body: some View {
        Section {
            ForEach(days.days.filter { $0.dayNumber != days.dayNumber }, id: \.dayNumber) { day in
                let label = VStack(alignment: .leading, spacing: 2) {
                    Text("Day \(day.dayNumber)\(day.name.isEmpty ? "" : " · \(day.name)")")
                    Text(day.pathId == nil ? "\(day.date) · not on live.axti.me" : day.date)
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let pathId = day.pathId {
                    NavigationLink(value: ResultsRoute.event(EventLink(
                        clubURL: clubURL, clubName: clubName, pathId: pathId,
                        title: day.name.isEmpty ? "Day \(day.dayNumber)" : day.name))) { label }
                } else {
                    label
                }
            }
        } header: {
            Text(days.title)
        }
    }
}

/// A line of the combined results: place, car and class, driver, each day's best, the total and
/// the gap. A driver without a combined place says why ("No time on day 1", "Day 1 only").
struct CombinedRowView: View {
    let row: CombinedRow
    let runGroup: LiveRunGroup?
    var showsClass = true
    var layout: ResultsRowLayout = .narrow
    var placeLit = false

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if layout == .narrow { narrow } else { wide }
        }
        .opacity(row.cameBack ? 1 : 0.7)
        .accessibilityElement(children: .combine)
    }

    private var narrow: some View {
        AdaptiveRow(alignment: .firstTextBaseline, spacing: 12) {
            // At the accessibility sizes the place sits beside the car number, over the name.
            if !typeSize.isAccessibilitySize { rank }
            VStack(alignment: .leading, spacing: 2) {
                if typeSize.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) { rank; carAndClass }
                        VStack(alignment: .leading, spacing: 2) { rank; carAndClass }
                    }
                } else {
                    carAndClass
                }
                Text(row.driver.name)
                Text(days).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if let note = row.note { noteView(note) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if row.timeMs > 0 {
                    Text(ResultsBoard.time(row.timeMs)).font(.body.monospacedDigit().weight(.semibold))
                }
                if row.gapMs > 0 {
                    Text(ResultsBoard.gap(row.gapMs)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var wide: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            rank
            carAndClass.fixedSize().frame(minWidth: 80, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.driver.name).lineLimit(1)
                if let note = row.note { noteView(note) }
            }
            .frame(minWidth: 110, maxWidth: .infinity, alignment: .leading)
            ForEach(Array(row.dayBests.enumerated()), id: \.offset) { i, ms in
                stat("Day \(i + 1)", ResultsBoard.time(ms))
            }
            stat("Total", ResultsBoard.time(row.timeMs), bold: true)
            if layout != .compact { stat("Gap", ResultsBoard.gap(row.gapMs)) }
        }
    }

    /// "D1 48.512 · D2 47.100", a dash for a day without a time.
    private var days: String {
        row.dayBests.enumerated().map { "D\($0.offset + 1) \($0.element > 0 ? ResultsBoard.time($0.element) : "–")" }
            .joined(separator: " · ")
    }

    private func noteView(_ note: String) -> some View {
        Text(note).font(.caption.bold()).foregroundStyle(.orange)
    }

    private var rank: some View {
        Text(row.rank > 0 ? "\(row.rank)" : "–")
            .font(.headline.monospacedDigit())
            .frame(minWidth: 28, alignment: .trailing)
            .highlighted(placeLit)
    }

    private var carAndClass: some View {
        HStack(spacing: 6) {
            Text("#\(row.driver.carNumber)").font(.headline).fixedSize()
            if showsClass { Text(row.driver.className).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            if let runGroup, !runGroup.color.isEmpty {
                Circle().fill(Color(hex: runGroup.color)).frame(width: 8, height: 8)
                    .accessibilityLabel(runGroup.name)
            }
        }
    }

    private func stat(_ label: String, _ value: String, bold: Bool = false) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(value.isEmpty ? "–" : value)
                .font(bold ? .body.monospacedDigit().weight(.semibold) : .body.monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .fixedSize()
        .frame(minWidth: 64, alignment: .trailing)
    }
}

/// A driver's combined places on day 2 or later, for their sheet.
struct CombinedPlaces: View {
    let driver: ResultDriver

    var body: some View {
        let d = driver
        Section("Combined") {
            place("Overall", d.rankCombinedOverall, d.combinedMs, d.diffCombinedOverallMs)
            if !d.isFun { place("PAX", d.rankCombinedPax, d.combinedPaxMs, d.diffCombinedPaxMs) }
            if d.combinedFlags & 1 != 0 {
                LabeledContent("Class", value: "Changed class, no combined place")
            } else {
                place("Class", d.rankCombinedClass, d.paxClass.isEmpty ? d.combinedMs : d.combinedPaxMs, d.diffCombinedClassMs)
            }
            ForEach(Array(d.dayBestMs.enumerated()), id: \.offset) { i, ms in
                LabeledContent("Day \(i + 1) best", value: ms > 0 ? ResultsBoard.time(ms) : "No time")
                    .monospacedDigit()
            }
        }
    }

    private func place(_ label: String, _ rank: Int, _ ms: Int, _ gap: Int) -> some View {
        LabeledContent(label) {
            HStack(spacing: 8) {
                Text(rank > 0 ? ordinal(rank) : "–").bold()
                Text(ResultsBoard.time(ms)).monospacedDigit()
                if gap > 0 { Text(ResultsBoard.gap(gap)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
    }
}

/// A followed car's run, over the top of the results. Tapping opens the driver.
struct FollowBanner: View {
    let notice: FollowNotice
    let driver: ResultDriver?
    let combined: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: notice.kind == .changed ? "exclamationmark.circle.fill" : "flag.checkered")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(driver?.name ?? "A car you follow").font(.subheadline.bold())
                    Text(notice.text(driver: driver, combined: combined)).font(.subheadline.monospacedDigit())
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
            .padding(.top, 4)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("followBanner")
    }
}
