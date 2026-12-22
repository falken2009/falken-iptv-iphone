import SwiftUI

// MARK: - Données du replay (Xtream « catch-up »)

struct LiveStream: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let icon: URL?
    let archiveDays: Int
    let hasArchive: Bool
    let categoryID: String?
    /// Identifiant de la chaîne dans le guide XMLTV
    let epgKey: String?

    enum Keys: String, CodingKey {
        case stream_id, name, stream_icon, tv_archive, tv_archive_duration, category_id, epg_channel_id
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = c.flex(.stream_id) ?? ""
        name = c.flex(.name) ?? "Chaîne"
        icon = c.flexURL(.stream_icon)
        hasArchive = c.flex(.tv_archive) == "1"
        archiveDays = c.flex(.tv_archive_duration).flatMap { Int($0) } ?? 0
        categoryID = c.flex(.category_id)
        epgKey = c.flex(.epg_channel_id).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct ArchiveProgramme: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let desc: String?
    let start: Date
    let stop: Date
    /// Heure de début telle que le serveur l'écrit (son fuseau horaire), utilisée dans le lien de replay
    let serverStart: String
    let hasArchive: Bool

    enum Keys: String, CodingKey {
        case id, title, description, start, end, stop, start_timestamp, stop_timestamp, has_archive
    }

    init(id: String, title: String, desc: String?, start: Date, stop: Date, serverStart: String, hasArchive: Bool) {
        self.id = id
        self.title = title
        self.desc = desc
        self.start = start
        self.stop = stop
        self.serverStart = serverStart
        self.hasArchive = hasArchive
    }

    /// Les serveurs varient : dates en secondes ou en texte, has_archive en « 1 » ou « true »
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = c.flex(.id) ?? UUID().uuidString
        title = Self.decode64(c.flex(.title)) ?? "Programme"
        desc = Self.decode64(c.flex(.description))
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func text(_ key: Keys) -> Date? { c.flex(key).flatMap { local.date(from: String($0.prefix(19))) } }
        let startStamp = c.flex(.start_timestamp).flatMap { Double($0) } ?? 0
        let stopStamp = c.flex(.stop_timestamp).flatMap { Double($0) } ?? 0
        start = startStamp > 0 ? Date(timeIntervalSince1970: startStamp) : (text(.start) ?? .distantPast)
        stop = stopStamp > 0 ? Date(timeIntervalSince1970: stopStamp) : (text(.stop) ?? text(.end) ?? start.addingTimeInterval(3600))
        serverStart = c.flex(.start) ?? ""
        let archive = c.flex(.has_archive)?.lowercased()
        hasArchive = archive == "1" || archive == "true"
    }

    /// Programme du guide (XMLTV), quand le fournisseur ne donne pas la liste du replay
    init(guide p: Programme) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        self.init(id: p.id, title: p.title, desc: p.desc, start: p.start, stop: p.stop,
                  serverStart: f.string(from: p.start), hasArchive: true)
    }

    /// Créneau d'une heure, quand on ne connaît pas du tout le programme du jour
    static func slot(_ start: Date) -> ArchiveProgramme {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let h = start.formatted(date: .omitted, time: .shortened)
        let e = start.addingTimeInterval(3600).formatted(date: .omitted, time: .shortened)
        return ArchiveProgramme(id: "slot-\(start.timeIntervalSince1970)", title: "\(h) – \(e) · programme inconnu",
                                desc: nil, start: start, stop: start.addingTimeInterval(3600),
                                serverStart: f.string(from: start), hasArchive: true)
    }

    var isSlot: Bool { id.hasPrefix("slot-") }

    /// Les titres Xtream sont encodés en base64
    private static func decode64(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        if let data = Data(base64Encoded: value), let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return text
        }
        return value
    }
}

struct ArchiveTable: Decodable {
    var listings: [ArchiveProgramme] = []

    enum Keys: String, CodingKey { case epg_listings }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        // Liste, ou objet indexé selon les serveurs
        if let list = try? c.decode([Lenient<ArchiveProgramme>].self, forKey: .epg_listings) {
            listings = list.compactMap(\.value)
        } else if let dict = try? c.decode([String: Lenient<ArchiveProgramme>].self, forKey: .epg_listings) {
            listings = dict.values.compactMap(\.value)
        }
    }
}

// MARK: - Écran Replay

struct CatchUpView: View {
    @EnvironmentObject var store: PlaylistStore
    @EnvironmentObject var parental: ParentalStore
    @State private var streams: [LiveStream] = []
    @State private var categoryNames: [String: String] = [:]
    @State private var loading = true
    @State private var error: String?
    @State private var search = ""
    @State private var selected: LiveStream?

    @State private var programmes: [ArchiveProgramme] = []
    @State private var loadingProgrammes = false
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var playing: PlayItem?
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var channels: [LiveStream] {
        let withArchive = streams.filter { stream in
            stream.hasArchive && !parental.isLocked(stream.categoryID.flatMap { categoryNames[$0] } ?? "")
        }
        return search.isEmpty ? withArchive : withArchive.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.xtream == nil {
                    XtreamRequiredView(kind: "Replay")
                } else {
                    if sizeClass == .compact {
                        // iPhone : une seule colonne à la fois, sinon les jours n'ont plus de place
                        if selected == nil {
                            channelList
                        } else {
                            programmePane
                        }
                    } else {
                        HStack(spacing: 0) {
                            channelList
                                .frame(width: 280)
                            Rectangle()
                                .fill(.white.opacity(0.15))
                                .frame(width: 1)
                                .ignoresSafeArea()
                            programmePane
                        }
                    }
                }
            }
            .background(KingBackground(dimmed: true))
            .navigationTitle(selected?.name ?? "Replay")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Rechercher une chaîne")
            .toolbar {
                // Deuxième moyen de choisir le jour : un menu en haut à droite
                ToolbarItem(placement: .topBarTrailing) {
                    if let stream = selected {
                        Menu {
                            ForEach(days(for: stream), id: \.self) { d in
                                Button(dayLabel(d)) { day = d }
                            }
                        } label: {
                            Label(dayLabel(day), systemImage: "calendar")
                        }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    if sizeClass == .compact, selected != nil {
                        Button { selected = nil } label: { Label("Chaînes", systemImage: "chevron.left") }
                    } else {
                        HomeButton()
                    }
                }
            }
            .task { await loadStreams() }
            .task(id: selected?.id) { await loadProgrammes() }
            .fullScreenCover(item: $playing) { item in
                PlayerView(item: item)
            }
        }
    }

    // Colonne de gauche : chaînes avec replay
    private var channelList: some View {
        List(channels) { stream in
            let isOn = stream.id == selected?.id
            Button {
                selected = stream
                day = Calendar.current.startOfDay(for: .now)
            } label: {
                HStack(spacing: 10) {
                    AsyncImage(url: stream.icon) { image in
                        image.resizable().scaledToFit()
                    } placeholder: {
                        Image(systemName: "tv").foregroundStyle(.secondary)
                    }
                    .frame(width: 40, height: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stream.name).lineLimit(1)
                        Text("\(stream.archiveDays) j de replay")
                            .font(.caption2)
                            .foregroundStyle(isOn ? .white.opacity(0.85) : .secondary)
                    }
                }
                .foregroundStyle(.white)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(isOn ? Color.kingRed.opacity(0.85) : Color.black.opacity(0.35))
        }
        .kingBackground()
        .overlay {
            if loading {
                ProgressView()
            } else if let error {
                Text(error).foregroundStyle(.red).padding()
            } else if channels.isEmpty && search.isEmpty {
                ContentUnavailableView(
                    "Pas de replay",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Aucune chaîne de ton abonnement ne propose le replay.")
                )
            }
        }
    }

    // Partie droite : jours puis programmes déjà diffusés
    @ViewBuilder
    private var programmePane: some View {
        if let stream = selected {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(days(for: stream), id: \.self) { d in
                            // Zone de toucher explicite : le simple Button ne répondait pas sur certains iPhone
                            Text(dayLabel(d))
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(d == day ? Color.kingRed : Color.black.opacity(0.4), in: Capsule())
                                .overlay(Capsule().stroke(.white.opacity(d == day ? 0.9 : 0.25), lineWidth: 1))
                                .foregroundStyle(.white)
                                .contentShape(Capsule())
                                .onTapGesture { day = d }
                                .accessibilityAddTraits(.isButton)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                }

                let items = programmes(on: day)
                if items.first?.isSlot == true {
                    Text("Programme de ce jour inconnu : choisis l'heure à revoir. Les noms des émissions apparaîtront au fil des jours (ouvre le Guide une fois par jour).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                        .padding(.bottom, 6)
                }
                List(items) { p in
                    Button {
                        play(p, on: stream)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Text(p.start.formatted(date: .omitted, time: .shortened))
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .frame(width: 52, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(p.title).font(.headline).lineLimit(1)
                                if let d = p.desc {
                                    Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Text("\(Int(p.stop.timeIntervalSince(p.start) / 60)) min")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .foregroundStyle(Color.kingRed)
                        }
                        .foregroundStyle(.white)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.black.opacity(0.35))
                }
                .kingBackground()
                .overlay {
                    if loadingProgrammes {
                        ProgressView()
                    } else if items.isEmpty {
                        ContentUnavailableView("Rien à revoir ce jour-là", systemImage: "calendar.badge.clock")
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "Choisis une chaîne",
                systemImage: "clock.arrow.circlepath",
                description: Text("Sélectionne une chaîne à gauche pour revoir ses programmes.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Logique

    private func days(for stream: LiveStream) -> [Date] {
        let today = Calendar.current.startOfDay(for: .now)
        let count = min(max(stream.archiveDays, 1), 14)
        return (0..<count).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: today) }
    }

    private func dayLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Aujourd'hui" }
        if Calendar.current.isDateInYesterday(date) { return "Hier" }
        return date.formatted(.dateTime.weekday(.abbreviated).day()).capitalized
    }

    private func programmes(on day: Date) -> [ArchiveProgramme] {
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
        let now = Date()
        // 1) liste du fournisseur (has_archive pas toujours renseigné : la chaîne a le replay, ça suffit)
        let fromProvider = programmes.filter { $0.start >= day && $0.start < next && $0.stop < now }
        if !fromProvider.isEmpty { return fromProvider.sorted { $0.start > $1.start } }
        // 2) guide XMLTV gardé sur l'iPhone (fournisseur ou xmltvfr.fr)
        if let stream = selected {
            let fromGuide = (EPGStore.shared?.programmes(forKey: stream.epgKey, name: stream.name) ?? [])
                .filter { $0.start >= day && $0.start < next && $0.stop < now }
                .map(ArchiveProgramme.init(guide:))
            if !fromGuide.isEmpty { return fromGuide.sorted { $0.start > $1.start } }
        }
        // 3) créneaux d'une heure pour pouvoir revoir quand même
        var slots: [ArchiveProgramme] = []
        var t = day
        while t < next, t.addingTimeInterval(3600) < now {
            slots.append(.slot(t))
            t = t.addingTimeInterval(3600)
        }
        return slots.reversed()
    }

    private func play(_ programme: ArchiveProgramme, on stream: LiveStream) {
        guard let url = store.xtream?.replayURL(stream: stream, programme: programme) else { return }
        let title = programme.isSlot ? "\(stream.name) · \(programme.title.components(separatedBy: " · ").first ?? "")" : "\(stream.name) · \(programme.title)"
        playing = PlayItem(title: title, url: url, isReplay: true)
    }

    private func loadStreams() async {
        guard streams.isEmpty, let api = store.xtream else { loading = false; return }
        defer { loading = false }
        do {
            streams = try await api.liveStreams()
            let categories = (try? await api.liveCategories()) ?? []
            categoryNames = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            error = nil
        } catch {
            self.error = Net.message(for: error)
        }
    }

    private func loadProgrammes() async {
        guard let stream = selected, let api = store.xtream else { return }
        loadingProgrammes = true
        defer { loadingProgrammes = false }
        programmes = (try? await api.archive(streamID: stream.id)) ?? []
    }
}
