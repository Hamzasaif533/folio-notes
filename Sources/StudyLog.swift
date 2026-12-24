import SwiftUI

/// One stretch of focus time (a pause, or another notebook, starts a new one).
struct StudyEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var start: Date
    var seconds: Double
    /// The notebook that was open (nil in the library), and its name back then.
    var notebook: UUID? = nil
    var title: String? = nil
    /// The focus session ran to its end here. Stopping early keeps the minutes only.
    var full = false
}

/// The sums behind the Study page, kept apart from the screen.
enum StudyMath {
    /// Time that runs past midnight counts for both days.
    static func split(from start: Date, to end: Date, calendar: Calendar = .current) -> [(start: Date, seconds: Double)] {
        guard end > start else { return [] }
        var parts: [(start: Date, seconds: Double)] = []
        var a = start
        while a < end, parts.count < 60 {
            let next = calendar.dateInterval(of: .day, for: a)?.end ?? end
            let b = next > a ? min(next, end) : end
            parts.append((start: a, seconds: b.timeIntervalSince(a)))
            a = b
        }
        return parts
    }

    /// Seconds for each day (keyed by the start of the day).
    static func totals(_ entries: [StudyEntry], calendar: Calendar = .current) -> [Date: Double] {
        var d: [Date: Double] = [:]
        for e in entries { d[calendar.startOfDay(for: e.start), default: 0] += e.seconds }
        return d
    }

    /// Days in a row with at least a minute of focus. Today only counts once you've started, but
    /// not having started yet doesn't break the streak.
    static func streak(_ totals: [Date: Double], today: Date, calendar: Calendar = .current) -> Int {
        func studied(_ d: Date) -> Bool { (totals[d] ?? 0) >= 60 }
        var day = calendar.startOfDay(for: today)
        var n = 0
        if !studied(day) {
            guard let y = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = calendar.startOfDay(for: y)
        }
        while studied(day) {
            n += 1
            guard let y = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = calendar.startOfDay(for: y)
        }
        return n
    }

    /// The seven days of the week that is `offset` weeks from this one (0 = this week, −1 = last week).
    static func week(_ offset: Int, today: Date, calendar: Calendar = .current) -> [Date] {
        let there = calendar.date(byAdding: .weekOfYear, value: offset, to: today) ?? today
        let start = calendar.dateInterval(of: .weekOfYear, for: there)?.start ?? calendar.startOfDay(for: there)
        return (0..<7).map { calendar.startOfDay(for: calendar.date(byAdding: .day, value: $0, to: start) ?? start) }
    }

    /// "1 h 25 min", "45 min", "under 1 min".
    static func text(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        if m == 0 { return seconds >= 1 ? "under 1 min" : "0 min" }
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }
}

/// Every focus session, kept in the library's folder (so backups have it too).
@MainActor
final class StudyLog: ObservableObject {
    static let shared = StudyLog()

    @Published private(set) var entries: [StudyEntry] = []
    /// Minutes to reach each day (0 = no goal).
    @Published var goalMinutes = 120 { didSet { if goalMinutes != oldValue, !loading { save() } } }
    private(set) var totals: [Date: Double] = [:]

    private struct File: Codable {
        var goalMinutes: Int
        var entries: [StudyEntry]
    }

    nonisolated static let fileName = "study.json"
    nonisolated private static let queue = DispatchQueue(label: "folio.study", qos: .utility)
    private let url: URL
    private var loading = false

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        url = docs.appendingPathComponent("Folio", isDirectory: true).appendingPathComponent(Self.fileName)
        reload()
    }

    /// Reads the history again (at launch, and after restoring a backup).
    func reload() {
        loading = true
        defer { loading = false }
        guard let data = try? Data(contentsOf: url) else {
            entries = []
            totals = [:]
            return
        }
        guard let f = try? JSONDecoder().decode(File.self, from: data) else {
            // A damaged file is put aside, never written over.
            let aside = url.deletingLastPathComponent().appendingPathComponent("study-damaged-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            entries = []
            totals = [:]
            return
        }
        entries = f.entries
        goalMinutes = f.goalMinutes
        totals = StudyMath.totals(entries)
    }

    func add(from start: Date, to end: Date, notebook: UUID?, title: String?, full: Bool) {
        // A few seconds by accident aren't study time.
        guard full || end.timeIntervalSince(start) >= 5 else { return }
        let parts = StudyMath.split(from: start, to: end)
        for (i, p) in parts.enumerated() {
            entries.append(StudyEntry(start: p.start, seconds: p.seconds, notebook: notebook, title: title,
                                      full: full && i == parts.count - 1))
        }
        guard !parts.isEmpty else { return }
        totals = StudyMath.totals(entries)
        save()
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        totals = StudyMath.totals(entries)
        save()
    }

    /// Waits until the last save is on disk.
    func flush() { Self.queue.sync {} }

    private func save() {
        let file = File(goalMinutes: goalMinutes, entries: entries)
        let url = url
        Self.queue.async {
            guard let data = try? JSONEncoder().encode(file) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
