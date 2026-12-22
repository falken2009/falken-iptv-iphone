import Foundation

// MARK: - Guide des programmes (format XMLTV)

nonisolated struct Programme: Codable, Hashable, Identifiable, Sendable {
    let channel: String
    let title: String
    let desc: String?
    let start: Date
    let stop: Date

    var id: String { "\(channel)|\(start.timeIntervalSince1970)" }

    func isOn(at date: Date) -> Bool { start <= date && date < stop }

    func progress(at date: Date) -> Double {
        let total = stop.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        return min(max(date.timeIntervalSince(start) / total, 0), 1)
    }
}

/// Nom de chaîne simplifié pour reconnaître la même chaîne d'une source à l'autre :
/// « FR: TF1 HD », « TF1 FHD », « TF1.fr » → « tf1 »
enum ChannelName {
    private static let rules: [(NSRegularExpression, String)] = [
        (#"^\s*\|?[a-z]{2,3}\s*[:|\-]\s*"#, ""),
        (#"\.(fr|be|ch|ca|uk|com)$"#, ""),
        (#"\b(fhd|uhd|hd|sd|4k|hevc|h265|h264|1080p?|720p?|backup|direct|live)\b"#, " "),
        (#"\+"#, "plus"),
        (#"[^a-z0-9]"#, "")
    ].compactMap { pattern, with in (try? NSRegularExpression(pattern: pattern)).map { ($0, with) } }

    /// Résultats gardés en mémoire : avec des milliers de chaînes, tout recalculer bloquait l'écran
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    static func simplify(_ name: String) -> String {
        lock.lock()
        let known = cache[name]
        lock.unlock()
        if let known { return known }
        var n = name.lowercased().folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR"))
        for (regex, with) in rules {
            n = regex.stringByReplacingMatches(in: n, range: NSRange(n.startIndex..., in: n), withTemplate: with)
        }
        lock.lock()
        cache[name] = n
        lock.unlock()
        return n
    }
}

/// Lecture en flux du fichier XMLTV : ne garde que tes chaînes et les 36 prochaines heures,
/// pour rester rapide même avec un guide de plusieurs centaines de Mo.
nonisolated final class XMLTVParser: NSObject, XMLParserDelegate {
    private var wanted: Set<String>
    private let wantedNames: Set<String>
    /// Nom simplifié → identifiant de la chaîne dans ce guide
    private(set) var names: [String: String] = [:]
    private var channelID: String?
    private let from: Date
    private let to: Date

    private var result: [String: [Programme]] = [:]
    private var channel: String?
    private var start: Date?
    private var stop: Date?
    private var title: String?
    private var desc: String?
    private var buffer = ""
    private var collecting = false

    private let withZone: DateFormatter
    private let plain: DateFormatter

    init(wanted: Set<String>, wantedNames: Set<String> = [], from: Date, to: Date) {
        self.wanted = wanted
        self.wantedNames = wantedNames
        self.from = from
        self.to = to

        withZone = DateFormatter()
        withZone.locale = Locale(identifier: "en_US_POSIX")
        withZone.dateFormat = "yyyyMMddHHmmss Z"

        plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.timeZone = TimeZone(identifier: "UTC")
        plain.dateFormat = "yyyyMMddHHmmss"
    }

    func parse(_ fileURL: URL) -> [String: [Programme]] {
        guard let parser = XMLParser(contentsOf: fileURL) else { return [:] }
        parser.delegate = self
        parser.parse()
        for key in result.keys {
            result[key]?.sort { $0.start < $1.start }
        }
        return result
    }

    private func date(_ value: String?) -> Date? {
        guard let s = value?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return withZone.date(from: s) ?? plain.date(from: String(s.prefix(14)))
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "channel":
            let id = attributeDict["id"]?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            channelID = id
            let simple = ChannelName.simplify(id)
            if !simple.isEmpty, wantedNames.contains(simple) {
                wanted.insert(id)
                if names[simple] == nil { names[simple] = id }
            }
        case "display-name":
            if channelID != nil {
                buffer = ""
                collecting = true
            }
        case "programme":
            channelID = nil
            let ch = attributeDict["channel"]?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            if wanted.contains(ch),
               let s = date(attributeDict["start"]),
               let e = date(attributeDict["stop"]),
               e > from, s < to {
                channel = ch
                start = s
                stop = e
                title = nil
                desc = nil
            } else {
                channel = nil
            }
        case "title", "desc":
            if channel != nil {
                buffer = ""
                collecting = true
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collecting { buffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch elementName {
        case "display-name":
            if collecting, let id = channelID {
                let simple = ChannelName.simplify(buffer)
                if !simple.isEmpty, wantedNames.contains(simple) {
                    wanted.insert(id)
                    if names[simple] == nil { names[simple] = id }
                }
            }
            collecting = false
        case "channel":
            channelID = nil
        case "title":
            if collecting, title == nil { title = buffer.trimmingCharacters(in: .whitespacesAndNewlines) }
            collecting = false
        case "desc":
            if collecting, desc == nil { desc = buffer.trimmingCharacters(in: .whitespacesAndNewlines) }
            collecting = false
        case "programme":
            if let ch = channel, let s = start, let e = stop {
                let t = (title?.isEmpty == false) ? title! : "Programme"
                let d = (desc?.isEmpty == false) ? desc : nil
                result[ch, default: []].append(Programme(channel: ch, title: t, desc: d, start: s, stop: e))
            }
            channel = nil
        default:
            break
        }
    }
}

@MainActor
final class EPGStore: ObservableObject {
    @Published private(set) var programmes: [String: [Programme]] = [:]
    /// Nom de chaîne simplifié → clé du guide (quand l'identifiant de la playlist ne correspond pas)
    @Published private(set) var names: [String: String] = [:]
    /// Source utilisée au dernier chargement (affichée dans Réglages)
    @Published private(set) var sourceLabel = ""

    /// Guide public français, utilisé quand celui du fournisseur est vide ou incomplet
    static let publicGuide = URL(string: "https://xmltvfr.fr/xmltv/xmltv_tnt.xml")!
    /// Programmes passés gardés pour le replay
    static let historyDays = 8.0
    @Published private(set) var isLoading = false
    @Published private(set) var lastUpdate: Date?
    @Published var errorMessage: String?
    @Published var customURL: String {
        didSet { defaults.set(customURL, forKey: "epgCustomURL") }
    }

    private let defaults = UserDefaults.standard

    private var cacheURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("epg.json")
    }

    /// Accès au guide depuis le lecteur (barre d'infos de la chaîne)
    static weak var shared: EPGStore?

    func programmes(forKey key: String) -> [Programme] { programmes[key] ?? [] }

    /// Programmes d'une chaîne par son identifiant de guide, sinon par son nom
    func programmes(forKey key: String?, name: String) -> [Programme] {
        if let key, let list = programmes[key] { return list }
        if let k = names[ChannelName.simplify(name)] { return programmes[k] ?? [] }
        return []
    }

    private var namesURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("epg-noms.json")
    }

    init() {
        customURL = defaults.string(forKey: "epgCustomURL") ?? ""
        lastUpdate = defaults.object(forKey: "epgLastUpdate") as? Date
        if let data = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode([String: [Programme]].self, from: data) {
            programmes = cached
        }
        if let data = try? Data(contentsOf: namesURL),
           let cached = try? JSONDecoder().decode([String: String].self, from: data) {
            names = cached
        }
        Self.shared = self
    }

    func current(for channel: Channel, at date: Date = .now) -> Programme? {
        programmes(forKey: channel.epgKey, name: channel.name).first { $0.isOn(at: date) }
    }

    func schedule(for channel: Channel, from date: Date = .now) -> [Programme] {
        programmes(forKey: channel.epgKey, name: channel.name).filter { $0.stop > date }
    }

    /// Priorité : lien saisi à la main, puis guide Xtream, puis lien indiqué dans la playlist
    private func sourceURL(store: PlaylistStore) -> URL? {
        let custom = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return URL(string: custom) }
        if let api = store.xtream { return api.epgURL }
        return store.playlistEPGURL
    }

    /// Mise à jour automatique au démarrage, au plus toutes les 6 heures
    func refreshIfNeeded(store: PlaylistStore) async {
        if let last = lastUpdate, Date().timeIntervalSince(last) < 6 * 3600, !programmes.isEmpty { return }
        await reload(store: store, manual: false)
    }

    func reload(store: PlaylistStore, manual: Bool = true) async {
        guard !isLoading else { return }
        errorMessage = nil

        let wanted = Set(store.channels.compactMap(\.epgKey))
        guard !store.channels.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        // Hors de l'écran : il peut y avoir des milliers de noms à simplifier
        let channelNames = store.channels.map(\.name)
        let wantedNames = await Task.detached(priority: .userInitiated) {
            Set(channelNames.map { ChannelName.simplify($0) }.filter { !$0.isEmpty })
        }.value
        guard !wanted.isEmpty || !wantedNames.isEmpty else {
            if manual { errorMessage = AppError.noEPGIDs.errorDescription }
            return
        }

        // 1) guide du fournisseur (ou lien saisi), 2) guide public français si le premier est vide ou incomplet
        var sources: [(String, URL)] = []
        if let url = sourceURL(store: store) { sources.append(("fournisseur", url)) }
        sources.append(("xmltvfr.fr", Self.publicGuide))

        var merged: [String: [Programme]] = [:]
        var mergedNames: [String: String] = [:]
        var used: [String] = []
        var lastError: Error?
        let from = Date().addingTimeInterval(-Self.historyDays * 86_400)
        let to = Date().addingTimeInterval(36 * 3600)

        for (label, url) in sources {
            do {
                let tempFile = try await Net.download(from: url, timeout: 240)
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("epg-\(label).xml")
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: tempFile, to: file)

                let (parsed, foundNames) = await Task.detached(priority: .userInitiated) { () -> ([String: [Programme]], [String: String]) in
                    let parser = XMLTVParser(wanted: wanted, wantedNames: wantedNames, from: from, to: to)
                    let result = parser.parse(file)
                    return (result, parser.names)
                }.value
                try? FileManager.default.removeItem(at: file)

                if !parsed.isEmpty {
                    // La première source garde la priorité pour une même chaîne
                    for (k, v) in parsed where merged[k] == nil { merged[k] = v }
                    for (k, v) in foundNames where mergedNames[k] == nil { mergedNames[k] = v }
                    used.append(label)
                }
            } catch {
                lastError = error
            }
            // Assez de chaînes couvertes : inutile d'aller plus loin
            let covered = store.channels.filter { ch in
                (ch.epgKey.map { merged[$0] != nil } ?? false) || mergedNames[ChannelName.simplify(ch.name)] != nil
            }.count
            if covered * 2 >= max(store.channels.count, 1) { break }
        }

        guard !merged.isEmpty else {
            if manual || programmes.isEmpty {
                errorMessage = lastError.map { Net.message(for: $0) } ?? AppError.emptyEPG.errorDescription
            }
            return
        }

        // Historique : les programmes passés déjà connus restent (replay des jours précédents)
        let limit = from
        var withHistory = merged
        for (k, old) in programmes {
            let kept = old.filter { $0.stop > limit }
            guard !kept.isEmpty else { continue }
            let fresh = withHistory[k] ?? []
            let starts = Set(fresh.map(\.start))
            withHistory[k] = (kept.filter { !starts.contains($0.start) } + fresh).sorted { $0.start < $1.start }
        }
        for (k, v) in names where mergedNames[k] == nil { mergedNames[k] = v }

        programmes = withHistory
        names = mergedNames
        sourceLabel = used.joined(separator: " + ")
        lastUpdate = .now
        defaults.set(lastUpdate, forKey: "epgLastUpdate")
        try? JSONEncoder().encode(withHistory).write(to: cacheURL)
        try? JSONEncoder().encode(mergedNames).write(to: namesURL)
    }
}
