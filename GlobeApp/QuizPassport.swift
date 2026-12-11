import Foundation
import SwiftUI

/// App modes, exactly as in the gizmo.
enum AppMode {
    case explore
    case quiz
}

extension Country: Identifiable {
    var id: String { name }
}

extension Country: Equatable {
    static func == (lhs: Country, rhs: Country) -> Bool {
        lhs.name == rhs.name
    }
}

// MARK: - Passport

/// Passport stamps, gizmo rules:
/// - A stamp is earned only by answering that flag correctly in
///   Learn Flags.
/// - Getting that same flag wrong later removes its stamp
///   ("Miss a flag and its stamp disappears").
/// - Reset wipes all stamps, no confirmation.
/// - Storage is local only: an array of country names plus a
///   has-answered flag, same keys as the gizmo's localStorage.
final class PassportStore: ObservableObject {

    @Published private(set) var stamps: [String]
    @Published private(set) var hasAnswered: Bool

    private static let stampsKey = "globeExplorerPassportV1"
    private static let hasAnsweredKey = "globeExplorerHasAnsweredV1"

    init() {
        stamps = UserDefaults.standard.stringArray(
            forKey: PassportStore.stampsKey) ?? []
        hasAnswered = UserDefaults.standard.bool(
            forKey: PassportStore.hasAnsweredKey)
    }

    var knownNames: Set<String> { Set(stamps) }

    /// Record a quiz answer for the correct country of the question.
    func recordAnswer(correct: Bool, country: Country) {
        hasAnswered = true
        UserDefaults.standard.set(true, forKey: PassportStore.hasAnsweredKey)
        if correct {
            if !stamps.contains(country.name) {
                stamps.append(country.name)
            }
        } else {
            stamps.removeAll { $0 == country.name }
        }
        UserDefaults.standard.set(stamps, forKey: PassportStore.stampsKey)
    }

    /// Red Reset button: wipe all stamps, no confirmation.
    /// `hasAnswered` is deliberately not cleared (gizmo behaviour),
    /// so the passport button stays visible.
    func reset() {
        stamps = []
        UserDefaults.standard.set(stamps, forKey: PassportStore.stampsKey)
    }

    /// Stamps grouped by continent in gizmo order. Stored names with
    /// no geography record are skipped in display (gizmo behaviour).
    func groupedStamps(
        borderData: BorderData
    ) -> [(continent: String, countries: [Country])] {
        let order = ["North America", "South America", "Europe",
                     "Africa", "Asia", "Oceania", "Antarctica"]
        let byName = Dictionary(
            borderData.countries.map { ($0.name, $0) },
            uniquingKeysWith: { first, _ in first })
        var groups: [String: [Country]] = [:]
        for name in stamps {
            guard let country = byName[name] else { continue }
            let continent = order.contains(country.continent)
                ? country.continent : "Oceania"
            groups[continent, default: []].append(country)
        }
        return order.compactMap { continent in
            guard let countries = groups[continent], !countries.isEmpty
            else { return nil }
            return (continent, countries.sorted { $0.name < $1.name })
        }
    }
}

// MARK: - Quiz deck

struct QuizQuestion {
    var correct: Country
    var options: [Country]
    var picked: Country?
    var isCorrect: Bool? {
        guard let picked else { return nil }
        return picked.name == correct.name
    }
}

/// Learn Flags deck using Andy's Under Stand Cycle Algorithm
/// (AnkiWeb 2075550082), adapted to binary quiz answers:
/// Pass 1 every flag once randomized; Pass 2 weakest first;
/// Pass 3 extra repeats scaled by weakness; Pass 4 timed-order
/// returns with graduation after two confident hits; then a new
/// cycle starts weakest-first with stats reset. State persists
/// locally as JSON in UserDefaults; every answer also appends a
/// row to Documents/understand-cycle.csv for tracking/export.
final class QuizEngine {

    private struct CardStats: Codable {
        var attempts = 0
        var correct = 0
        var wrong = 0
        var confidentHits = 0
        var graduated = false
        var dueAt: Date?
        var tier: Int {
            if attempts == 0 { return 3 }
            if wrong > 0 && correct == 0 { return 1 }
            if wrong >= correct { return 2 }
            if correct == attempts { return 5 }
            return 4
        }
    }

    private struct CycleState: Codable {
        var cycle = 1
        var pass = 1
        var queue: [String] = []
        var stats: [String: CardStats] = [:]
    }

    private var candidates: [Country] = []
    private var byName: [String: Country] = [:]
    private var state = CycleState()
    private var currentCard: Country?
    private let defaultsKey = "earthFidgetUnderStandCycleV1"

    func prepare(borderData: BorderData) {
        candidates = borderData.countries.filter { $0.hasFlag }
        byName = Dictionary(uniqueKeysWithValues: candidates.map { ($0.name, $0) })
        loadState()
        if state.queue.isEmpty { buildPass(state.pass) }
    }

    func resetDeck() {
        // Entering Learn Flags resumes the persisted cycle rather
        // than reshuffling, so a pass is truly seen exactly once.
        if state.queue.isEmpty { buildPass(state.pass) }
    }

    func nextQuestion(knownNames: Set<String>) -> QuizQuestion? {
        guard candidates.count >= 4 else { return nil }
        if state.queue.isEmpty { advancePass() }
        // Pass 4 is timed-order: earliest due first. If none is due
        // yet, still serve the earliest so the fidget never stalls.
        if state.pass == 4 {
            state.queue.sort {
                (state.stats[$0]?.dueAt ?? .distantPast)
                    < (state.stats[$1]?.dueAt ?? .distantPast)
            }
        }
        guard let name = state.queue.first,
              let correct = byName[name] else {
            state.queue.removeFirst()
            return nextQuestion(knownNames: knownNames)
        }
        currentCard = correct
        let restNames = Array(state.queue.dropFirst())
        let rest = restNames.compactMap { byName[$0] }
        let pool = rest.count > 1
            ? rest
            : candidates.filter { $0.name != correct.name }
        let distractors = Array(pool.shuffled().prefix(3))
        let options = (distractors + [correct]).shuffled()
        saveState()
        return QuizQuestion(correct: correct, options: options, picked: nil)
    }

    func recordAnswer(correct: Bool) {
        guard let currentCard else { return }
        if state.queue.first == currentCard.name {
            state.queue.removeFirst()
        } else {
            state.queue.removeAll { $0 == currentCard.name }
        }
        var stats = state.stats[currentCard.name] ?? CardStats()
        stats.attempts += 1
        if correct {
            stats.correct += 1
            stats.confidentHits += 1
        } else {
            stats.wrong += 1
            stats.confidentHits = 0
        }
        // Pass 4 timed intervals scaled to grade; two confident
        // hits graduate the card out of the cycle.
        let minutes: Double = correct ? 60 : 1
        stats.dueAt = Date().addingTimeInterval(minutes * 60)
        if state.pass == 4 && stats.confidentHits >= 2 {
            stats.graduated = true
        }
        state.stats[currentCard.name] = stats
        appendCSV(country: currentCard.name, correct: correct, stats: stats)
        saveState()
    }

    private func advancePass() {
        if state.pass >= 4 {
            // New cycle: weakest first (equivalent of Pass 2),
            // overall stats reset so the cycle is judged fresh.
            let weakest = sortedWeakestFirst()
            state.cycle += 1
            state.pass = 2
            state.stats = [:]
            state.queue = weakest
        } else {
            state.pass += 1
            buildPass(state.pass)
        }
        saveState()
    }

    private func buildPass(_ pass: Int) {
        switch pass {
        case 1:
            state.queue = candidates.map(\.name).shuffled()
        case 2:
            state.queue = sortedWeakestFirst()
        case 3:
            // Extra sightings scaled by weakness: tier 1 up to 5
            // total sightings in this pass, tier 5 zero repeats.
            // Round-robin weakest-first so repeats are spaced.
            let ordered = sortedWeakestFirst()
            var repeats: [String: Int] = [:]
            for name in ordered {
                let tier = state.stats[name]?.tier ?? 3
                repeats[name] = max(0, 5 - tier)
            }
            var queue: [String] = []
            var round = 0
            while true {
                let layer = ordered.filter { (repeats[$0] ?? 0) > round }
                if layer.isEmpty { break }
                queue.append(contentsOf: layer)
                round += 1
            }
            state.queue = queue
        case 4:
            state.queue = sortedWeakestFirst().filter {
                !(state.stats[$0]?.graduated ?? false)
            }
        default:
            state.queue = candidates.map(\.name).shuffled()
        }
    }

    private func sortedWeakestFirst() -> [String] {
        candidates.map(\.name).sorted { a, b in
            let sa = state.stats[a] ?? CardStats()
            let sb = state.stats[b] ?? CardStats()
            if sa.tier != sb.tier { return sa.tier < sb.tier }
            if sa.wrong != sb.wrong { return sa.wrong > sb.wrong }
            return a < b
        }
    }

    private func loadState() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(CycleState.self, from: data)
        else { return }
        state = decoded
        state.queue = state.queue.filter { byName[$0] != nil }
    }

    private func saveState() {
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    private func appendCSV(country: String, correct: Bool, stats: CardStats) {
        guard let dir = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("understand-cycle.csv")
        let formatter = ISO8601DateFormatter()
        let row = [
            formatter.string(from: Date()),
            String(state.cycle), String(state.pass),
            "\"\(country.replacingOccurrences(of: "\"", with: "\"\""))\"",
            correct ? "correct" : "wrong",
            String(stats.tier), String(stats.attempts),
            String(stats.correct), String(stats.wrong),
            stats.graduated ? "graduated" : ""
        ].joined(separator: ",") + "\n"
        if !FileManager.default.fileExists(atPath: url.path) {
            let header = "timestamp,cycle,pass,country,result,tier,attempts,correct,wrong,status\n"
            try? (header + row).write(to: url, atomically: true, encoding: .utf8)
        } else if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            if let data = row.data(using: .utf8) {
                try? handle.write(contentsOf: data)
            }
        }
    }
}
