import SwiftUI

/// Spaced repetition for one notebook: start reviewing it, say how well you remembered it after
/// going over it, and see when to review it next.
struct ReviewPanel: View {
    @EnvironmentObject var store: LibraryStore
    let notebookId: UUID
    var onDone: () -> Void = {}

    private var notebook: Notebook? { store.notebook(notebookId) }

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Theme.action)
                Text("Review").font(.system(.title3, design: .serif).weight(.semibold))
            }
            if let nb = notebook, let r = nb.review {
                status(r)
                Text("Gone over it? How well did you remember it?")
                    .font(.subheadline.weight(.semibold))
                VStack(spacing: 8) {
                    ForEach(ReviewState.Grade.allCases) { g in
                        gradeButton(g, current: r)
                    }
                }
                Button(role: .destructive) {
                    store.setReview(notebookId, nil)
                } label: {
                    Label("Stop Reviewing", systemImage: "calendar.badge.minus")
                        .font(.subheadline)
                }
                .padding(.top, 2)
            } else {
                Text("Folio will tell you when to go over this notebook again. Each time you review it, say how well you remembered it: the better you know it, the longer until the next review (1 day, 3 days, about a week, then weeks and months).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    store.setReview(notebookId, .start())
                } label: {
                    Label("Start Reviewing", systemImage: "calendar.badge.plus")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.action))
                }
                .buttonStyle(PressableStyle())
                Text("First review: tomorrow").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: 420)
    }

    private func status(_ r: ReviewState) -> some View {
        let due = r.isDue()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(due ? Color.orange : Color.green).frame(width: 9, height: 9)
                Text(due ? ReviewState.dueText(r.due) : "Next review: " + ReviewState.dayText(r.due))
                    .font(.headline)
                    .foregroundStyle(due ? Color.orange : Color.primary)
            }
            Group {
                if let last = r.last {
                    Text("Last reviewed \(ReviewState.dayText(last)) · \(r.count) review\(r.count == 1 ? "" : "s")")
                } else {
                    Text("Not reviewed yet")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
    }

    private func gradeButton(_ g: ReviewState.Grade, current r: ReviewState) -> some View {
        let after = r.next(g)
        let tint: Color = [Color.red, .orange, .green, .blue][g.rawValue]
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            store.setReview(notebookId, after)
            onDone()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(g.title).font(.subheadline.weight(.bold)).foregroundStyle(tint)
                    Text(g.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(intervalText(after.interval)).font(.subheadline.weight(.semibold))
                    Text(ReviewState.dayText(after.due)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(tint.opacity(0.45), lineWidth: 1.2))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }

    private func intervalText(_ days: Double) -> String {
        let d = Int(days)
        if d == 1 { return "1 day" }
        if d < 14 { return "\(d) days" }
        if d < 60 { return "\(Int((Double(d) / 7).rounded())) weeks" }
        return "\(Int((Double(d) / 30).rounded())) months"
    }
}
