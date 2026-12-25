import SwiftUI
import os

// MARK: - Journal : savoir ce qui se passait quand l'appli s'est fermée toute seule

/// Garde les dernières actions dans un fichier. Au lancement suivant, si l'appli ne s'était pas fermée
/// normalement, elles sont affichées dans Réglages. Aucun lien ni identifiant n'y est écrit.
enum Journal {
    private static let queue = DispatchQueue(label: "falken.journal", qos: .utility)
    private static let activeKey = "journalActive"
    private static let crashKey = "journalCrash"
    private static var lines: [String] = []

    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("journal.txt")
    }

    /// À appeler une fois au lancement
    static func start() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: activeKey), let last = try? String(contentsOf: file, encoding: .utf8), !last.isEmpty {
            defaults.set(last, forKey: crashKey)
        }
        try? FileManager.default.removeItem(at: file)
        setActive(true)
        log("Ouverture")
    }

    /// Appli à l'écran ou non : fermée à la main ou en arrière-plan, ce n'est pas un plantage
    static func setActive(_ active: Bool) {
        UserDefaults.standard.set(active, forKey: activeKey)
    }

    static func log(_ text: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        // Mémoire encore disponible : proche de zéro, c'est l'iPhone qui ferme l'appli
        let free = os_proc_available_memory() / 1_048_576
        let line = "\(time) · \(text) · mémoire libre \(free) Mo"
        queue.async {
            lines = Array((lines + [line]).suffix(40))
            try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }

    static var lastCrash: String? { UserDefaults.standard.string(forKey: crashKey) }
    static func forget() { UserDefaults.standard.removeObject(forKey: crashKey) }
}

struct JournalSettingsSection: View {
    @State private var text = Journal.lastCrash

    var body: some View {
        if let text {
            Section {
                Text(text)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                ShareLink(item: text) { Label("Partager", systemImage: "square.and.arrow.up") }
                Button("Effacer", role: .destructive) {
                    Journal.forget()
                    self.text = nil
                }
            } header: {
                Text("Dernière fermeture inattendue")
            } footer: {
                Text("Ce que faisait l'appli juste avant de se fermer toute seule. Aucun identifiant n'y figure.")
            }
            .listRowBackground(Color.black.opacity(0.35))
        }
    }
}
