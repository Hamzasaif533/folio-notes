import AVFoundation
import SwiftUI
import UIKit

/// One recording made in a notebook.
struct AudioRecording: Codable, Identifiable, Hashable {
    var id = UUID()
    var startedAt = Date()
    /// Seconds of sound (pauses left out).
    var duration: Double = 0
    var title: String?

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return startedAt.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Where and when something was written while recording: the stroke's box on its page and the
/// moment in the recording. Playing back lights these up; tapping one plays from that moment.
struct AudioMark: Codable {
    var page: UUID
    var rec: UUID
    var t: Double
    var rect: CGRect
}

/// The playing or recording position. Kept apart from `NotebookAudio` because it changes ten
/// times a second: only the small bars watch it, not the whole editor.
@MainActor
final class AudioClock: ObservableObject {
    @Published var time: Double = 0
    /// Microphone level while recording, 0...1.
    @Published var level: Double = 0
}

/// Records sound with a notebook, links each stroke written while recording to that moment,
/// and plays recordings back. One recorder and one player for the whole app.
@MainActor
final class NotebookAudio: NSObject, ObservableObject {
    static let shared = NotebookAudio()

    @Published private(set) var recordings: [AudioRecording] = []
    /// The recording being made (paused or not).
    @Published private(set) var recordingId: UUID?
    @Published private(set) var recordingPaused = false
    /// The recording in the player (the player bar shows while this is set).
    @Published private(set) var playerId: UUID?
    @Published private(set) var isPlaying = false
    @Published var rate: Float = 1 { didSet { player?.rate = rate } }
    /// Bumped when the playback position jumps (a tap on writing, a skip), so the page follows.
    @Published private(set) var jumps = 0

    let clock = AudioClock()

    private(set) var notebookId: UUID?
    private var dir: URL?
    private var marks: [AudioMark] = []
    /// Marks of one recording in time order (made when needed).
    private var sortedCache: (rec: UUID, marks: [AudioMark])?
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var saveTask: Task<Void, Never>?

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted(_:)),
                                               name: AVAudioSession.interruptionNotification, object: nil)
    }

    var isRecording: Bool { recordingId != nil }
    var hasPlayer: Bool { playerId != nil }

    func duration(of id: UUID) -> Double {
        if id == recordingId { return recorder?.currentTime ?? 0 }
        if id == playerId, let p = player { return p.duration }
        return recordings.first { $0.id == id }?.duration ?? 0
    }

    // MARK: Notebook

    /// Shows this notebook's recordings (a recording in progress keeps going in its own notebook).
    func open(notebookId: UUID, dir: URL) {
        guard notebookId != self.notebookId, !isRecording else { return }
        closePlayer()
        self.notebookId = notebookId
        self.dir = dir
        sortedCache = nil
        struct Index: Codable { var recordings: [AudioRecording]; var marks: [AudioMark] }
        if let data = try? Data(contentsOf: dir.appendingPathComponent("audio.json")),
           let index = try? JSONDecoder().decode(Index.self, from: data) {
            recordings = index.recordings
            marks = index.marks
        } else {
            recordings = []
            marks = []
        }
    }

    /// The notebook was closed: a recording in it is finished and saved.
    func close(notebookId: UUID) {
        guard notebookId == self.notebookId else { return }
        if isRecording { stopRecording() }
        closePlayer()
        saveNow()
        self.notebookId = nil
        dir = nil
        recordings = []
        marks = []
        sortedCache = nil
    }

    private func fileURL(_ id: UUID) -> URL? {
        dir?.appendingPathComponent(id.uuidString + ".m4a")
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        guard let dir else { return }
        struct Index: Codable { var recordings: [AudioRecording]; var marks: [AudioMark] }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Index(recordings: recordings, marks: marks)) {
            try? data.write(to: dir.appendingPathComponent("audio.json"), options: .atomic)
        }
    }

    // MARK: Recording

    /// Starts recording. Calls back with a message when it couldn't.
    func startRecording(failed: @escaping (String) -> Void) {
        guard !isRecording, dir != nil else { return }
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                if granted { self.beginRecording(failed: failed) }
                else { failed("Folio can't use the microphone. Turn it on in Settings › Privacy › Microphone.") }
            }
        }
    }

    private func beginRecording(failed: (String) -> Void) {
        guard !isRecording, let dir else { return }
        closePlayer()
        let rec = AudioRecording()
        guard let url = fileURL(rec.id) else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            // Speech-quality AAC: about 15 MB an hour.
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 22_050,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
            ]
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else { throw NSError(domain: "Folio", code: 1) }
            recorder = r
        } catch {
            failed("Recording couldn't start.")
            return
        }
        recordings.insert(rec, at: 0)
        recordingId = rec.id
        recordingPaused = false
        clock.time = 0
        saveNow()
        startTimer()
    }

    func togglePauseRecording() {
        guard let r = recorder else { return }
        if recordingPaused {
            // After a call the microphone has to be asked for again.
            try? AVAudioSession.sharedInstance().setActive(true)
            guard r.record() else { return }
        } else {
            r.pause()
        }
        recordingPaused.toggle()
    }

    func stopRecording() {
        guard let r = recorder, let id = recordingId else { return }
        let length = r.currentTime
        r.stop()
        recorder = nil
        recordingId = nil
        recordingPaused = false
        if let i = recordings.firstIndex(where: { $0.id == id }) {
            // currentTime is 0 once stopped; the file knows its real length.
            if let url = fileURL(id), let p = try? AVAudioPlayer(contentsOf: url) {
                recordings[i].duration = p.duration
            } else {
                recordings[i].duration = length
            }
        }
        saveNow()
        stopTimer()
        clock.level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// A stroke was written: remember when, if this notebook is recording.
    func noteStroke(notebookId: UUID, page: UUID, rect: CGRect) {
        guard notebookId == self.notebookId, let id = recordingId, !recordingPaused, let r = recorder,
              !rect.isNull, !rect.isEmpty else { return }
        marks.append(AudioMark(page: page, rec: id, t: r.currentTime, rect: rect))
        if sortedCache?.rec == id { sortedCache = nil }
        scheduleSave()
    }

    // MARK: Playing

    func play(_ id: UUID, from time: Double? = nil) {
        guard !isRecording, let url = fileURL(id) else { return }
        if playerId != id || player == nil {
            player?.stop()
            guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
            p.enableRate = true
            p.rate = rate
            p.delegate = self
            p.prepareToPlay()
            player = p
            playerId = id
        }
        guard let p = player else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        if let time { p.currentTime = min(max(time, 0), max(p.duration - 0.1, 0)) }
        p.play()
        isPlaying = true
        clock.time = p.currentTime
        if time != nil { jumps += 1 }
        startTimer()
    }

    func togglePlay() {
        guard let p = player, let id = playerId else { return }
        if p.isPlaying {
            p.pause()
            isPlaying = false
        } else {
            play(id)
        }
    }

    func seek(to time: Double) {
        guard let p = player else { return }
        p.currentTime = min(max(time, 0), p.duration)
        clock.time = p.currentTime
        jumps += 1
    }

    func skip(_ seconds: Double) { seek(to: (player?.currentTime ?? 0) + seconds) }

    func closePlayer() {
        let had = player != nil
        player?.stop()
        player = nil
        playerId = nil
        isPlaying = false
        guard !isRecording else { return }
        stopTimer()
        // Music from another app can carry on.
        if had { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    var playerDuration: Double { player?.duration ?? 0 }

    // MARK: Library

    func rename(_ id: UUID, to title: String) {
        guard let i = recordings.firstIndex(where: { $0.id == id }) else { return }
        recordings[i].title = title.trimmingCharacters(in: .whitespaces)
        saveNow()
    }

    func delete(_ id: UUID) {
        guard id != recordingId else { return }
        if id == playerId { closePlayer() }
        recordings.removeAll { $0.id == id }
        marks.removeAll { $0.rec == id }
        sortedCache = nil
        if let url = fileURL(id) { try? FileManager.default.removeItem(at: url) }
        saveNow()
    }

    // MARK: Marks

    private func sortedMarks(_ rec: UUID) -> [AudioMark] {
        if let c = sortedCache, c.rec == rec { return c.marks }
        let list = marks.filter { $0.rec == rec }.sorted { $0.t < $1.t }
        sortedCache = (rec, list)
        return list
    }

    /// What was written in the few seconds up to `time` of the recording in the player.
    func recentMarks(window: Double = 3) -> [AudioMark] {
        guard let rec = playerId else { return [] }
        let list = sortedMarks(rec)
        let t = clock.time
        // The first mark after `time` (binary search), then back over the window.
        var lo = 0, hi = list.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if list[mid].t <= t { lo = mid + 1 } else { hi = mid }
        }
        var out: [AudioMark] = []
        var i = lo - 1
        while i >= 0, list[i].t > t - window {
            out.append(list[i])
            i -= 1
        }
        return out
    }

    /// The recording and moment linked to writing at this point of a page, if any. Writing in the
    /// recording that's open in the player wins; then the smallest box (the most exact match).
    func moment(at point: CGPoint, page: UUID) -> (rec: UUID, t: Double)? {
        let hits = marks.filter { $0.page == page && $0.rect.insetBy(dx: -10, dy: -10).contains(point) }
        guard !hits.isEmpty else { return nil }
        let best = hits.min { a, b in
            let pa = a.rec == playerId ? 0 : 1, pb = b.rec == playerId ? 0 : 1
            if pa != pb { return pa < pb }
            return a.rect.width * a.rect.height < b.rect.width * b.rect.height
        }!
        return (best.rec, best.t)
    }

    /// Any writing in this notebook is linked to a recording.
    var hasMarks: Bool { !marks.isEmpty }

    // MARK: Clock

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        if let r = recorder {
            clock.time = r.currentTime
            r.updateMeters()
            // -50 dB and below is silence.
            clock.level = Double(max(0, min(1, (r.averagePower(forChannel: 0) + 50) / 50)))
        } else if let p = player {
            if clock.time != p.currentTime { clock.time = p.currentTime }
        }
    }

    @objc nonisolated private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
        Task { @MainActor in
            // A call or another app took the sound: the recorder and player stop on their own.
            if self.isRecording { self.recordingPaused = true }
            if self.isPlaying { self.isPlaying = false }
        }
    }
}

extension NotebookAudio: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.clock.time = self.playerDuration
        }
    }
}

/// "1:05" or "1:02:05".
func formatAudioTime(_ t: Double) -> String {
    let s = max(0, Int(t.rounded(.down)))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Views

/// The list of a notebook's recordings, with the big Record button (opens from the mic button).
struct RecordingsPanel: View {
    @ObservedObject var audio: NotebookAudio
    @ObservedObject var clock: AudioClock
    var onMessage: (String) -> Void
    var onClose: () -> Void
    @State private var renaming: AudioRecording?
    @State private var newTitle = ""
    @State private var deleting: AudioRecording?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recordings").font(.system(.title3, design: .serif).weight(.semibold))
            Button {
                if audio.isRecording {
                    audio.stopRecording()
                } else {
                    audio.startRecording(failed: onMessage)
                    onClose()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: audio.isRecording ? "stop.fill" : "record.circle")
                        .font(.system(size: 20, weight: .semibold))
                    Text(audio.isRecording ? "Stop Recording" : "Record").font(.headline)
                    Spacer()
                    if audio.isRecording {
                        Text(formatAudioTime(clock.time)).font(.headline.monospacedDigit())
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 50)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.red))
            }
            .buttonStyle(PressableStyle())

            if audio.recordings.isEmpty {
                Text("Record a lecture while you write. Later, tap your writing to hear what was being said, and watch your notes light up as it plays.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(audio.recordings) { rec in
                            row(rec)
                            if rec.id != audio.recordings.last?.id { Divider() }
                        }
                    }
                }
                .frame(maxHeight: 320)
                if audio.hasMarks {
                    Label("While a recording plays, tap your writing to hear that moment.", systemImage: "hand.tap")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .frame(width: 340)
        .alert("Rename Recording", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let r = renaming { audio.rename(r.id, to: newTitle) } }
        }
        .alert(deleting.map { "Delete “\($0.displayTitle)”?" } ?? "",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { if let r = deleting { audio.delete(r.id) } }
        } message: {
            Text("The sound is gone for good. Your writing stays.")
        }
    }

    private func row(_ rec: AudioRecording) -> some View {
        let live = rec.id == audio.recordingId
        let inPlayer = rec.id == audio.playerId
        return HStack(spacing: 12) {
            Button {
                if inPlayer { audio.togglePlay() } else { audio.play(rec.id, from: 0) }
            } label: {
                Image(systemName: inPlayer && audio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(live ? Color.secondary : Theme.action)
            }
            .buttonStyle(PressableStyle())
            .disabled(live || audio.isRecording)
            VStack(alignment: .leading, spacing: 2) {
                Text(rec.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(live ? "Recording… \(formatAudioTime(clock.time))" : formatAudioTime(audio.duration(of: rec.id)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(live ? Color.red : Color.secondary)
            }
            Spacer()
            if !live {
                Menu {
                    Button { newTitle = rec.title ?? ""; renaming = rec } label: { Label("Rename", systemImage: "pencil") }
                    Button(role: .destructive) { deleting = rec } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 20)).foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                }
            }
        }
        .padding(.vertical, 8)
    }
}

/// While recording: a red dot, the time, the sound level, pause and stop.
struct RecorderBar: View {
    @ObservedObject var audio: NotebookAudio
    @ObservedObject var clock: AudioClock

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
                .opacity(audio.recordingPaused ? 0.35 : 1)
            Text(formatAudioTime(clock.time))
                .font(.subheadline.monospacedDigit().weight(.semibold))
            // A small level meter, so you can see it's hearing you.
            HStack(spacing: 2) {
                ForEach(0..<5) { i in
                    Capsule()
                        .fill(Color.red.opacity(clock.level > Double(i) / 5 ? 0.9 : 0.2))
                        .frame(width: 3, height: 6 + CGFloat(i) * 3)
                }
            }
            .animation(.easeOut(duration: 0.1), value: clock.level)
            Divider().frame(height: 20)
            Button { audio.togglePauseRecording() } label: {
                Image(systemName: audio.recordingPaused ? "record.circle" : "pause.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(audio.recordingPaused ? "Resume Recording" : "Pause Recording")
            Button { audio.stopRecording() } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.red)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Stop Recording")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 48)
        .clearGlass(Capsule())
    }
}

/// While a recording is in the player: play/pause, skip, a scrubber, speed and close.
struct PlayerBar: View {
    @ObservedObject var audio: NotebookAudio
    @ObservedObject var clock: AudioClock
    @State private var scrubbing: Double?

    var body: some View {
        let total = max(audio.playerDuration, 0.1)
        HStack(spacing: 6) {
            Button { audio.skip(-10) } label: { icon("gobackward.10") }
                .buttonStyle(PressableStyle())
            Button { audio.togglePlay() } label: {
                Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(PressableStyle())
            Button { audio.skip(10) } label: { icon("goforward.10") }
                .buttonStyle(PressableStyle())
            Text(formatAudioTime(scrubbing ?? clock.time))
                .font(.caption.monospacedDigit().weight(.semibold))
                .frame(minWidth: 44)
            Slider(value: Binding(get: { scrubbing ?? min(clock.time, total) }, set: { scrubbing = $0 }),
                   in: 0...total, onEditingChanged: { editing in
                if !editing, let s = scrubbing {
                    audio.seek(to: s)
                    scrubbing = nil
                }
            })
            .frame(width: 200)
            Text(formatAudioTime(total))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 44)
            Menu {
                ForEach([0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { r in
                    Button { audio.rate = r } label: {
                        if audio.rate == r { Label(rateText(r), systemImage: "checkmark") } else { Text(rateText(r)) }
                    }
                }
            } label: {
                Text(rateText(audio.rate))
                    .font(.caption.weight(.bold))
                    .frame(width: 44, height: 36)
            }
            Button { audio.closePlayer() } label: { icon("xmark") }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Close Player")
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
        .clearGlass(Capsule())
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .frame(width: 36, height: 36)
    }

    private func rateText(_ r: Float) -> String {
        r == 1 ? "1×" : String(format: "%g×", r)
    }
}
