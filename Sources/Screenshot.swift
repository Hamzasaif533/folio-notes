import SwiftUI
import UIKit

/// The lasso's options (a second tap on the lasso): take a screenshot of part of the page.
struct LassoSettingsView: View {
    var onScreenshot: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Lasso")
                .font(.system(size: 22, weight: .regular, design: .serif))
                .frame(maxWidth: .infinity)
            Button(action: onScreenshot) {
                HStack(spacing: 12) {
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Theme.action)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Screenshot").font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                        Text("Drag a box over part of the page to copy, save or share it (with an AI app, say).")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
        }
        .padding(18)
        .frame(width: 320)
    }
}

/// Covers the page while taking a screenshot: drag a box, and the part inside it is captured.
/// The box is reported in window coordinates.
struct ScreenshotOverlay: View {
    var onCapture: (CGRect) -> Void
    var onCancel: () -> Void

    @State private var start: CGPoint?
    @State private var current: CGPoint?

    private var box: CGRect? {
        guard let a = start, let b = current else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            ZStack(alignment: .top) {
                // Dim everything except the box.
                Canvas { ctx, size in
                    var path = Path(CGRect(origin: .zero, size: size))
                    if let b = box {
                        path.addRect(b.offsetBy(dx: -origin.x, dy: -origin.y))
                    }
                    ctx.fill(path, with: .color(.black.opacity(0.32)), style: FillStyle(eoFill: true))
                    if let b = box {
                        let r = Path(b.offsetBy(dx: -origin.x, dy: -origin.y))
                        ctx.stroke(r, with: .color(.white), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { v in
                            if start == nil { start = v.startLocation }
                            current = v.location
                        }
                        .onEnded { _ in
                            let b = box
                            start = nil; current = nil
                            if let b, b.width > 12, b.height > 12 { onCapture(b) }
                        }
                )

                HStack(spacing: 12) {
                    Image(systemName: "camera.viewfinder")
                    Text("Drag over the part to capture").font(.subheadline.weight(.semibold))
                    Button("Cancel", action: onCancel)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.action)
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
                .background(Capsule().fill(.regularMaterial))
                .padding(.top, geo.safeAreaInsets.top + 12)
            }
        }
        .ignoresSafeArea()
    }
}

struct ScreenshotImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// What to do with a screenshot: copy it, save it to Photos, share it, or put it on the page.
struct ScreenshotPanel: View {
    let image: UIImage
    var canAddToPage: Bool
    var onAddToPage: () -> Void
    var onDone: (String?) -> Void

    @State private var sharing = false

    var body: some View {
        ScrollView {
            panel
        }
        .sheet(isPresented: $sharing) {
            ActivityView(items: [image])
        }
    }

    private var panel: some View {
        VStack(spacing: 16) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 460)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            HStack(spacing: 10) {
                action("doc.on.doc", "Copy") {
                    UIPasteboard.general.image = image
                    onDone("Copied")
                }
                action("square.and.arrow.down", "Save") {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                    onDone("Saved to Photos")
                }
                action("square.and.arrow.up", "Share") { sharing = true }
                if canAddToPage {
                    action("photo.badge.plus", "Add to Page") { onAddToPage() }
                }
            }
        }
        .padding(18)
    }

    private func action(_ symbol: String, _ title: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                Text(title).font(.caption.weight(.semibold))
            }
            .foregroundStyle(Theme.action)
            .frame(maxWidth: .infinity)
            .frame(height: 62)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.action.opacity(0.12)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}
