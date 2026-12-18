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
    /// The class group shown, "" for every class.
    @State private var group = ""
    @State private var search = ""
    @State private var selected: ResultDriver?
    /// The photos screen is open (A8), and the car it shows (nil for every photo).
    @State private var photosShown = false
    @State private var photosCar: Int?
    /// "Photos of this car" was tapped in the driver's sheet: opened once the sheet is gone.
    @State private var pendingPhotosCar: Int?
    /// The list's width, which picks how much every row shows.
    @State private var listWidth: Double = 0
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
            realtime: SocketIOClient(baseURL: local.serverURL), liveURL: local.liveURL))
    }

    private var liveModel: LiveEventModel? { model as? LiveEventModel }
    private var localModel: LocalEventModel? { model as? LocalEventModel }

    var body: some View {
        List {
            Section {
                header
                if let localModel { LocalSourceRows(model: localModel, clubName: clubName) }
                Picker("Results", selection: $view) {
                    ForEach(ResultsView.allCases) { Text($0.title).tag($0) }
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
        .listStyle(.insetGrouped)
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { listWidth = $0 }
        .searchable(text: $search, prompt: "Name, number or class")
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
        .toolbar {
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
        .onAppear { model.attach() }
        .onDisappear { model.detach() }
    }

    private var groups: [String] { ResultsBoard.classGroups(model.drivers) }

    private func showPhotos(car: Int?) {
        photosCar = car
        photosShown = true
    }

    private var rows: [ResultRow] {
        let all: [ResultRow]
        if view == .class {
            // Searching with every class picked: one list, ranked within each driver's class.
            all = group.isEmpty
                ? groups.flatMap { ResultsBoard.rows(model.drivers, view: .class, group: $0) }
                : ResultsBoard.rows(model.drivers, view: .class, group: group)
        } else {
            all = ResultsBoard.rows(model.drivers, view: view)
        }
        return ResultsBoard.search(all, search)
    }

    @ViewBuilder private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !clubName.isEmpty {
                Text(clubName).font(.subheadline.bold()).foregroundStyle(.secondary)
            }
            if !model.event.subtitle.isEmpty {
                Text(model.event.subtitle).font(.subheadline).foregroundStyle(.secondary)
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
            if model.drivers.isEmpty {
                ContentUnavailableView("No drivers yet", systemImage: "car", description: Text("Results show here as cars run."))
            } else if !search.isEmpty && view != .runs && rows.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }

    private func rowButton(_ row: ResultRow) -> some View {
        Button {
            selected = row.driver
        } label: {
            ResultRowView(
                row: row, runGroup: model.runGroup(row.driver.runGroupId), showsClass: view != .class || !group.isEmpty,
                layout: ResultsRowLayout.forList(width: listWidth, largeText: typeSize.isAccessibilitySize))
        }
        .foregroundStyle(.primary)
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
            }
        } footer: {
            Text("Newest first.")
        }
    }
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
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            rank
            VStack(alignment: .leading, spacing: 2) {
                carAndClass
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
    }

    private var carAndClass: some View {
        HStack(spacing: 6) {
            Text("#\(row.driver.carNumber)").font(.headline)
            if showsClass { Text(row.driver.className).font(.subheadline).foregroundStyle(.secondary) }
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
        HStack(alignment: .firstTextBaseline, spacing: 12) {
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

    private struct Item: Hashable {
        let label: String
        let who: String
        let ms: Int
    }

    var body: some View {
        let items = entries
        if !items.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { ForEach(items, id: \.label) { tile($0) } }
                VStack(alignment: .leading, spacing: 4) { ForEach(items, id: \.label) { tile($0) } }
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
            Text(item.who).font(.caption).lineLimit(1)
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
                if !photos.isEmpty {
                    Section {
                        Button {
                            onShowPhotos(d.id)
                        } label: {
                            Label("Photos of this car (\(photos.count))", systemImage: "photo.on.rectangle")
                        }
                    }
                }
                Section("Places") {
                    place("Overall", d.rankOverall, d.bestMs, d.diffOverallMs)
                    if !d.isFun { place("PAX", d.rankPax, d.bestPaxMs, d.diffPaxMs) }
                    place("Class", d.rankClass, d.paxClass.isEmpty ? d.bestMs : d.bestPaxMs, d.diffClassMs)
                }
                Section("Runs") {
                    if runs.isEmpty { Text("No runs yet.").foregroundStyle(.secondary) }
                    ForEach(runs) { run in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Run \(run.driverRunNumber)")
                                let cones = ResultsBoard.coneDetail(run)
                                if !cones.isEmpty { Text(cones).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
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

    private func ordinal(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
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
