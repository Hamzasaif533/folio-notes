import SwiftUI
import Charts

/// The Study page: today's focus time and goal, your streak, a week at a time, and where the time went.
struct StudyView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject private var log = StudyLog.shared
    @ObservedObject private var timer = Pomodoro.shared
    /// Opened from the timer itself, so the timer isn't shown again.
    var showsTimer = true

    @State private var week = 0
    @State private var picked: Date?
    @State private var allTime = false
    @State private var showTimer = false

    var body: some View {
        // While you're focusing, the running time counts too.
        TimelineView(.periodic(from: .now, by: timer.isFocusing ? 15 : 60)) { ctx in
            content(now: ctx.date)
        }
    }

    private func content(now: Date) -> some View {
        let live = timer.liveEntry(at: now)
        var totals = log.totals
        let today = Calendar.current.startOfDay(for: now)
        if let live {
            for p in StudyMath.split(from: live.start, to: live.start.addingTimeInterval(live.seconds)) {
                totals[Calendar.current.startOfDay(for: p.start), default: 0] += p.seconds
            }
        }
        let days = StudyMath.week(week, today: now)
        let entries = log.entries + (live.map { [$0] } ?? [])
        return VStack(alignment: .leading, spacing: 18) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 18)], spacing: 18) {
                todayCard(totals[today] ?? 0, sessions: log.entries.filter { $0.full && $0.start >= today }.count)
                streakCard(StudyMath.streak(totals, today: now))
                if showsTimer { timerCard(now) }
            }
            weekCard(days: days, totals: totals, today: today)
            notebooksCard(entries.filter { e in
                allTime || (days.first.map { e.start >= $0 } ?? false) && Calendar.current.startOfDay(for: e.start) <= days[6]
            })
            if !log.entries.isEmpty { recentCard }
        }
        .animation(Motion.smooth, value: week)
        .animation(Motion.smooth, value: allTime)
        .animation(Motion.smooth, value: log.entries.count)
    }

    // MARK: Today

    private func todayCard(_ seconds: Double, sessions: Int) -> some View {
        let goal = Double(log.goalMinutes) * 60
        let part = goal > 0 ? min(seconds / goal, 1) : 0
        let reached = goal > 0 && seconds >= goal
        return HStack(spacing: 18) {
            if goal > 0 {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.1), lineWidth: 9)
                    Circle()
                        .trim(from: 0, to: max(part, 0.001))
                        .stroke(Theme.action, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(Motion.smooth, value: part)
                    if reached {
                        Image(systemName: "checkmark")
                            .font(.system(size: 24, weight: .bold))
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        Text("\(Int(part * 100))%").font(.system(size: 17, weight: .semibold).monospacedDigit())
                    }
                }
                .frame(width: 78, height: 78)
                .animation(Motion.pop, value: reached)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Today").font(.subheadline).foregroundStyle(.secondary)
                Text(StudyMath.text(seconds))
                    .font(.system(size: 26, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(sessions == 1 ? "1 full session" : "\(sessions) full sessions")
                    .font(.footnote).foregroundStyle(.secondary)
                Menu {
                    Picker("Daily Goal", selection: $log.goalMinutes) {
                        Text("No Goal").tag(0)
                        ForEach([30, 60, 90, 120, 150, 180, 240, 300, 360, 480], id: \.self) { m in
                            Text(StudyMath.text(Double(m) * 60)).tag(m)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(goal > 0 ? "Goal: \(StudyMath.text(goal))" : "Set a Goal")
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
                }
                .tint(Theme.action)
            }
            Spacer(minLength: 0)
        }
        .studyCard(minHeight: 128)
    }

    private func streakCard(_ days: Int) -> some View {
        HStack(spacing: 18) {
            Image(systemName: days > 0 ? "flame.fill" : "flame")
                .font(.system(size: 38, weight: .regular))
                .foregroundStyle(days > 0 ? Color.orange : Color.secondary)
                .frame(width: 60)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Streak").font(.subheadline).foregroundStyle(.secondary)
                Text(days == 1 ? "1 day" : "\(days) days").font(.system(size: 26, weight: .semibold))
                Text(days > 0 ? "Days in a row with focus time" : "Focus today to start one")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .studyCard(minHeight: 128)
    }

    private func timerCard(_ now: Date) -> some View {
        HStack(spacing: 14) {
            Button { showTimer = true } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(timer.phase.title)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    TimelineView(.periodic(from: .now, by: timer.isRunning ? 1 : 60)) { ctx in
                        Text(Pomodoro.format(timer.timeLeft(at: ctx.date)))
                            .font(.system(size: 34, weight: .semibold).monospacedDigit())
                    }
                    Text(timer.isRunning ? "Running" : (timer.isActive ? "Paused" : "Ready"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.97))
            .accessibilityHint("Shows the timer's settings")
            .popover(isPresented: $showTimer) { PomodoroPanel(timer: timer, showsStudy: false) }
            Spacer(minLength: 0)
            Button { timer.toggle() } label: {
                Image(systemName: timer.isRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(timer.phase.color))
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(timer.isRunning ? "Pause" : "Start")
        }
        .studyCard(minHeight: 128)
    }

    // MARK: Week

    private func weekTitle(_ days: [Date]) -> String {
        if week == 0 { return "This Week" }
        if week == -1 { return "Last Week" }
        let a = days[0].formatted(.dateTime.day().month(.abbreviated))
        return a + " – " + days[6].formatted(.dateTime.day().month(.abbreviated))
    }

    private func weekCard(days: [Date], totals: [Date: Double], today: Date) -> some View {
        let sum = days.reduce(0) { $0 + (totals[$1] ?? 0) }
        let counted = max(days.filter { $0 <= today }.count, 1)
        let shown = picked.flatMap { days.contains($0) ? $0 : nil } ?? (days.contains(today) ? today : nil)
        let names = days.map { $0.formatted(.dateTime.weekday(.abbreviated)) }
        let most = days.map { (totals[$0] ?? 0) / 60 }.max() ?? 0
        let goal = Double(log.goalMinutes)
        // Hours once there's more than an hour and a half to show.
        let top = max(most, goal, 30) * 1.18
        let inHours = top > 100
        let unit = inHours ? 60.0 : 1.0
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(weekTitle(days)).font(.title3.weight(.semibold))
                    Text("\(StudyMath.text(sum)) in total · \(StudyMath.text(sum / Double(counted))) a day")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                weekButton("chevron.left", "Week Before", enabled: true) { week -= 1 }
                weekButton("chevron.right", "Week After", enabled: week < 0) { week += 1 }
            }
            if let shown {
                Text("\(shown == today ? "Today" : shown.formatted(.dateTime.weekday(.wide).day().month())): \(StudyMath.text(totals[shown] ?? 0))")
                    .font(.subheadline.weight(.medium))
            } else {
                Text("Tap a day to see its time").font(.subheadline).foregroundStyle(.secondary)
            }
            Chart {
                ForEach(Array(days.enumerated()), id: \.element) { i, d in
                    BarMark(x: .value("Day", names[i]), y: .value(inHours ? "Hours" : "Minutes", (totals[d] ?? 0) / 60 / unit),
                            width: .fixed(26))
                        .cornerRadius(4)
                        .foregroundStyle(Theme.action.opacity(shown == nil || shown == d ? 1 : 0.5))
                        .accessibilityLabel(d.formatted(.dateTime.weekday(.wide).day().month()))
                        .accessibilityValue(StudyMath.text(totals[d] ?? 0))
                }
                if goal > 0 {
                    RuleMark(y: .value("Goal", goal / unit))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .foregroundStyle(Color.primary.opacity(0.45))
                        .annotation(position: .top, alignment: .trailing, spacing: 2) {
                            Text("Goal").font(.caption2).foregroundStyle(.secondary)
                        }
                }
            }
            .chartXScale(domain: names)
            .chartYScale(domain: 0...(top / unit))
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.primary.opacity(0.12))
                    AxisValueLabel {
                        if let n = v.as(Double.self) {
                            Text("\(n.formatted(.number.precision(.fractionLength(0...1)))) \(inHours ? "h" : "min")")
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks { _ in AxisValueLabel().font(.caption) }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    // The whole column can be tapped, not just the bar.
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .onTapGesture { p in
                            guard let plot = proxy.plotFrame else { return }
                            let x = p.x - geo[plot].origin.x
                            guard let name: String = proxy.value(atX: x), let i = names.firstIndex(of: name) else { return }
                            withAnimation(Motion.quick) { picked = days[i] }
                        }
                }
            }
            .frame(height: 210)
        }
        .studyCard()
    }

    private func weekButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            picked = nil
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.primary.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .foregroundStyle(Color.primary)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    // MARK: Notebooks

    private struct Share: Identifiable {
        let id: String
        let title: String
        let seconds: Double
    }

    private func name(_ e: StudyEntry) -> String {
        guard let id = e.notebook else { return "No notebook open" }
        return store.notebook(id)?.title ?? e.title ?? "Deleted notebook"
    }

    private func shares(_ entries: [StudyEntry]) -> [Share] {
        Dictionary(grouping: entries, by: { $0.notebook?.uuidString ?? "" })
            .compactMap { key, list in
                list.last.map { Share(id: key, title: name($0), seconds: list.reduce(0) { $0 + $1.seconds }) }
            }
            .sorted { $0.seconds > $1.seconds }
    }

    private func notebooksCard(_ entries: [StudyEntry]) -> some View {
        let list = shares(entries)
        let most = max(list.first?.seconds ?? 1, 1)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Time per Notebook").font(.title3.weight(.semibold))
                Spacer()
                Picker("Time per Notebook", selection: $allTime) {
                    Text("Week").tag(false)
                    Text("All Time").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 190)
            }
            if list.isEmpty {
                Text(log.entries.isEmpty
                     ? "Start the timer and open a notebook. The time you focus shows up here."
                     : "No focus time in this week.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
            ForEach(list.prefix(12)) { s in
                VStack(spacing: 6) {
                    HStack {
                        Text(s.title).lineLimit(1)
                        Spacer(minLength: 12)
                        Text(StudyMath.text(s.seconds)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.subheadline)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule().fill(Theme.action).frame(width: max(geo.size.width * s.seconds / most, 6))
                        }
                    }
                    .frame(height: 6)
                    .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
            if list.count > 12 {
                Text("And \(list.count - 12) more").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .studyCard()
    }

    // MARK: Recent

    private var recentCard: some View {
        let list = Array(log.entries.suffix(8).reversed())
        return VStack(alignment: .leading, spacing: 4) {
            Text("Recent Focus Time").font(.title3.weight(.semibold)).padding(.bottom, 6)
            ForEach(list) { e in
                HStack(spacing: 12) {
                    Image(systemName: e.full ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                        .foregroundStyle(e.full ? Theme.action : Color.secondary)
                        .accessibilityLabel(e.full ? "Full session" : "Part of a session")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name(e)).font(.subheadline).lineLimit(1)
                        Text(e.start.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Text(StudyMath.text(e.seconds)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    Menu {
                        Button(role: .destructive) { log.remove(e.id) } label: { Label("Remove", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 38, height: 38)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("More")
                }
                .padding(.vertical, 3)
            }
        }
        .studyCard()
    }
}

private extension View {
    func studyCard(minHeight: CGFloat = 0) -> some View {
        self
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.tileFill))
            .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
    }
}

/// The Study page as a sheet, from the timer inside a notebook.
struct StudySheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                StudyView(showsTimer: false).padding(20)
            }
            .background(Theme.libraryBackground.ignoresSafeArea())
            .navigationTitle("Study")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
