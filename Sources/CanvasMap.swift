import SwiftUI

/// Where each canvas was left (the middle of the screen in canvas units, and the zoom).
enum CanvasPlaces {
    private static let key = "folio.canvasPlaces"

    static func place(for id: UUID) -> (centre: CGPoint, zoom: CGFloat)? {
        guard let v = (UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]])?[id.uuidString],
              v.count == 3, v.allSatisfy(\.isFinite), v[2] > 0 else { return nil }
        return (CGPoint(x: v[0], y: v[1]), CGFloat(v[2]))
    }

    static func set(_ centre: CGPoint, zoom: CGFloat, for id: UUID) {
        var d = (UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]]) ?? [:]
        d[id.uuidString] = [Double(centre.x), Double(centre.y), Double(zoom)]
        UserDefaults.standard.set(d, forKey: key)
    }
}

/// What the canvas's minimap shows: a small picture of the notes, and the part on screen.
@MainActor
final class CanvasMap: ObservableObject {
    /// Everything written or placed on the board (null when it's empty).
    @Published var content: CGRect = .null
    /// The part of the board on screen.
    @Published var viewport: CGRect = .zero
    /// The notes, drawn small (it covers `pictureArea`).
    @Published var picture: UIImage?
    @Published var pictureArea: CGRect = .null
    /// There are notes, but none of them are on screen.
    @Published var lost = false

    var hasNotes: Bool { !content.isNull }

    /// The part of the board the map covers: all the notes, and wherever you are.
    var world: CGRect { Self.world(content: content, viewport: viewport) }

    nonisolated static func world(content: CGRect, viewport: CGRect) -> CGRect {
        let all = content.isNull ? viewport : content.union(viewport)
        let pad = max(all.width, all.height) * 0.06
        return all.insetBy(dx: -pad, dy: -pad)
    }

    /// How a rectangle of the board lies on a map of `size` that shows `world`.
    nonisolated static func onMap(_ r: CGRect, world: CGRect, size: CGSize) -> CGRect {
        guard world.width > 0, world.height > 0 else { return .zero }
        let s = min(size.width / world.width, size.height / world.height)
        let dx = (size.width - world.width * s) / 2, dy = (size.height - world.height * s) / 2
        return CGRect(x: (r.minX - world.minX) * s + dx, y: (r.minY - world.minY) * s + dy,
                      width: r.width * s, height: r.height * s)
    }

    /// The place on the board under a point on the map.
    nonisolated static func onBoard(_ p: CGPoint, world: CGRect, size: CGSize) -> CGPoint {
        guard world.width > 0, world.height > 0 else { return .zero }
        let s = min(size.width / world.width, size.height / world.height)
        let dx = (size.width - world.width * s) / 2, dy = (size.height - world.height * s) / 2
        return CGPoint(x: min(max((p.x - dx) / s + world.minX, world.minX), world.maxX),
                       y: min(max((p.y - dy) / s + world.minY, world.minY), world.maxY))
    }
}

/// The canvas's minimap: your notes, and a frame for where you are. Tap or drag to go there.
struct MinimapView: View {
    @ObservedObject var map: CanvasMap
    let paper: PaperColor
    @Binding var open: Bool
    /// Go to a place on the board (animated for a tap, not while dragging).
    let onGo: (CGPoint, Bool) -> Void
    let onShowAll: () -> Void

    private static let size = CGSize(width: 208, height: 146)
    /// The map stays still under your finger while you drag.
    @State private var heldWorld: CGRect?

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if open {
                panel.transition(.scale(scale: 0.3, anchor: .bottomTrailing).combined(with: .opacity))
            } else {
                Button { withAnimation(Motion.pop) { open = true } } label: {
                    Image(systemName: "map")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: 46, height: 46)
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .clearGlass(Circle())
                .accessibilityLabel("Show Minimap")
                .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button(action: onShowAll) {
                    Label("Show All Notes", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 8)
                        .frame(height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.95))
                .disabled(!map.hasNotes)
                .opacity(map.hasNotes ? 1 : 0.4)
                Spacer(minLength: 0)
                Button { withAnimation(Motion.pop) { open = false } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Close Minimap")
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 4)

            chart
                .frame(width: Self.size.width, height: Self.size.height)
                .background(Color(uiColor: paper.uiColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.12), lineWidth: 1))
                .padding([.horizontal, .bottom], 7)
        }
        .fixedSize()
        .clearGlass(RoundedRectangle(cornerRadius: 19, style: .continuous))
    }

    private var chart: some View {
        let world = heldWorld ?? map.world
        let here = CanvasMap.onMap(map.viewport, world: world, size: Self.size)
        return ZStack(alignment: .topLeading) {
            if let img = map.picture, !map.pictureArea.isNull {
                let r = CanvasMap.onMap(map.pictureArea, world: world, size: Self.size)
                Image(uiImage: img)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: max(r.width, 1), height: max(r.height, 1))
                    .offset(x: r.minX, y: r.minY)
            }
            if map.hasNotes {
                // The notes can be tiny next to an empty board, so mark where they are.
                let c = CanvasMap.onMap(map.content, world: world, size: Self.size)
                if max(c.width, c.height) < 14 {
                    Circle().fill(Theme.action)
                        .frame(width: 9, height: 9)
                        .offset(x: c.midX - 4.5, y: c.midY - 4.5)
                }
            }
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Theme.action.opacity(0.14))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Theme.action, lineWidth: 2))
                .frame(width: max(here.width, 8), height: max(here.height, 8))
                .offset(x: here.minX, y: here.minY)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if heldWorld == nil { heldWorld = map.world }
                    guard hypot(v.translation.width, v.translation.height) > 4, let w = heldWorld else { return }
                    onGo(CanvasMap.onBoard(v.location, world: w, size: Self.size), false)
                }
                .onEnded { v in
                    let w = heldWorld ?? map.world
                    if hypot(v.translation.width, v.translation.height) <= 4 {
                        onGo(CanvasMap.onBoard(v.location, world: w, size: Self.size), true)
                    }
                    withAnimation(Motion.smooth) { heldWorld = nil }
                }
        )
        .accessibilityElement()
        .accessibilityLabel(map.hasNotes ? "Minimap of your notes" : "Minimap, the canvas is empty")
    }
}

/// Shown when you've wandered off and none of your notes are on screen.
struct BackToNotesButton: View {
    @ObservedObject var map: CanvasMap
    let action: () -> Void

    var body: some View {
        ZStack {
            if map.lost {
                Button(action: action) {
                    Label("Back to My Notes", systemImage: "location.north.line.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 44)
                        .background(Capsule().fill(Theme.action))
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.94))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.pop, value: map.lost)
    }
}
