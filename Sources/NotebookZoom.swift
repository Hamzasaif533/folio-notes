import SwiftUI
import UIKit

/// Opening a notebook grows it out of its cover, and closing it shrinks it back.
///
/// It's a picture moving over the real screen, not iPadOS's own zoom (which lets a pinch or a swipe
/// close the notebook), and it keeps moving smoothly while the pages load underneath.
@MainActor
enum NotebookZoom {
    private static let covers = NSMapTable<NSUUID, UIView>.strongToWeakObjects()

    static func register(_ view: UIView, for id: UUID) { covers.setObject(view, forKey: id as NSUUID) }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.windows.first { $0.isKeyWindow }
    }

    /// Where a notebook's cover is on screen (nil when it isn't).
    private static func frame(of id: UUID, in window: UIWindow) -> CGRect? {
        guard let v = covers.object(forKey: id as NSUUID), v.window === window, v.bounds.width > 20 else { return nil }
        let f = v.convert(v.bounds, to: window)
        return window.bounds.intersects(f) ? f : nil
    }

    private static func quietly(_ change: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, change)
    }

    static func open(_ id: UUID, then present: @escaping () -> Void) {
        guard !Power.shared.noAnimations, let window, let from = frame(of: id, in: window),
              let shot = window.resizableSnapshotView(from: from, afterScreenUpdates: false, withCapInsets: .zero) else {
            present()
            return
        }
        let card = self.card(in: window, frame: from)
        shot.frame = card.bounds
        shot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.addSubview(shot)
        let desk = UIView(frame: card.bounds)
        desk.backgroundColor = Theme.deskBackground
        desk.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        desk.alpha = 0
        card.addSubview(desk)
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0, animations: {
            card.frame = window.bounds
            card.layer.cornerRadius = 0
        })
        UIView.animate(withDuration: 0.2, delay: 0.08, animations: { desk.alpha = 1 })
        // The movement is already on its way when the notebook starts loading.
        DispatchQueue.main.async { quietly(present) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.44) {
            UIView.animate(withDuration: 0.2, animations: { card.alpha = 0 }) { _ in card.removeFromSuperview() }
        }
    }

    static func close(_ id: UUID, then dismiss: @escaping () -> Void) {
        guard !Power.shared.noAnimations, let window, let shot = window.snapshotView(afterScreenUpdates: false) else {
            dismiss()
            return
        }
        let card = self.card(in: window, frame: window.bounds)
        card.layer.cornerRadius = 0
        card.isUserInteractionEnabled = false
        shot.frame = card.bounds
        shot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.addSubview(shot)
        quietly(dismiss)
        // A moment for the library to be back underneath.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            let to = frame(of: id, in: window)
            UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.95, initialSpringVelocity: 0, animations: {
                card.frame = to ?? window.bounds.insetBy(dx: window.bounds.width * 0.05, dy: window.bounds.height * 0.05)
                card.layer.cornerRadius = 8
            })
            UIView.animate(withDuration: 0.2, delay: to == nil ? 0.02 : 0.16, animations: { card.alpha = 0 }) { _ in
                card.removeFromSuperview()
            }
        }
    }

    private static func card(in window: UIWindow, frame: CGRect) -> UIView {
        let v = UIView(frame: frame)
        v.clipsToBounds = true
        v.layer.cornerRadius = 8
        v.layer.cornerCurve = .continuous
        // Over the notebook, which is put on the window after this.
        v.layer.zPosition = 10_000
        window.addSubview(v)
        return v
    }
}

/// Marks where a notebook's cover is, for the zoom.
struct CoverAnchor: UIViewRepresentable {
    let id: UUID

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        NotebookZoom.register(v, for: id)
        return v
    }

    func updateUIView(_ v: UIView, context: Context) { NotebookZoom.register(v, for: id) }
}
