import UIKit
import SwiftUI

/// Battery Saver: off, on, or on by itself in Low Power Mode / below a battery level.
enum SaverMode: String, CaseIterable, Identifiable {
    case off, on, auto
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Off"
        case .on: return "On"
        case .auto: return "Automatic"
        }
    }
}

/// How the floating bars look.
enum GlassStyle: String, CaseIterable, Identifiable {
    case clear, regular, solid
    var id: String { rawValue }
    var title: String {
        switch self {
        case .clear: return "Clear"
        case .regular: return "Regular"
        case .solid: return "Solid"
        }
    }
}

/// Battery Saver, the look settings that cost battery, and a simple battery meter.
@MainActor
final class Power: ObservableObject {
    static let shared = Power()

    private enum Key {
        static let mode = "folio.saver"
        static let threshold = "folio.saverAt"
        static let dim = "folio.saverDim"
        static let glass = "folio.glass"
        static let reduceMotion = "folio.reduceMotion"
    }

    @Published var mode: SaverMode { didSet { store(mode.rawValue, Key.mode); update() } }
    /// Automatic turns on below this battery level (percent).
    @Published var threshold: Int { didSet { store(threshold, Key.threshold); update() } }
    /// How much darker the screen gets while Battery Saver is on (0…0.5).
    @Published var dim: Double { didSet { store(dim, Key.dim); applyBrightness() } }
    @Published var glassStyle: GlassStyle { didSet { store(glassStyle.rawValue, Key.glass) } }
    @Published var reduceMotion: Bool { didSet { store(reduceMotion, Key.reduceMotion) } }

    /// Battery Saver is working right now.
    @Published private(set) var active = false
    /// Battery used while Folio was on screen and not charging (percent and seconds).
    @Published private(set) var usedPercent: Double = 0
    @Published private(set) var usedSeconds: Double = 0
    @Published private(set) var charging = false

    /// What the bars really use (Battery Saver makes them solid).
    var effectiveGlass: GlassStyle { active ? .solid : glassStyle }
    var noAnimations: Bool { reduceMotion || active }

    /// Read from any thread (PDF tiles are set up off the main thread's watch).
    nonisolated static var saverOn: Bool { UserDefaults.standard.bool(forKey: "folio.saverActive") }

    private var appActive = true
    private var segment: (level: Float, time: Date)?
    private var baseBrightness: CGFloat?
    private var setBrightness: CGFloat?

    private init() {
        let d = UserDefaults.standard
        mode = SaverMode(rawValue: d.string(forKey: Key.mode) ?? "") ?? .off
        threshold = d.object(forKey: Key.threshold) as? Int ?? 30
        dim = d.object(forKey: Key.dim) as? Double ?? 0.2
        glassStyle = GlassStyle(rawValue: d.string(forKey: Key.glass) ?? "") ?? .clear
        reduceMotion = d.bool(forKey: Key.reduceMotion)
        UIDevice.current.isBatteryMonitoringEnabled = true

        let nc = NotificationCenter.default
        let names: [Notification.Name] = [.NSProcessInfoPowerStateDidChange, UIDevice.batteryLevelDidChangeNotification,
                                          UIDevice.batteryStateDidChangeNotification]
        for n in names {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.batteryChanged() }
            }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resigned() }
        }
        nc.addObserver(forName: UIScreen.brightnessDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.brightnessChanged() }
        }
        update()
        beginSegment()
    }

    /// Call once at launch so the observers are in place.
    func start() {}

    private func store(_ v: Any, _ key: String) { UserDefaults.standard.set(v, forKey: key) }

    private var level: Float { UIDevice.current.batteryLevel }

    private func update() {
        let on: Bool
        switch mode {
        case .off: on = false
        case .on: on = true
        case .auto:
            let l = level
            let low = l >= 0 && l * 100 < Float(threshold) && UIDevice.current.batteryState != .charging
            on = ProcessInfo.processInfo.isLowPowerModeEnabled || low
        }
        if on != active { active = on }
        UserDefaults.standard.set(on, forKey: "folio.saverActive")
        applyBrightness()
    }

    // MARK: Screen brightness

    /// Dims the screen while Battery Saver is on and Folio is in front; puts it back otherwise.
    private func applyBrightness() {
        let screen = UIScreen.main
        if active && appActive && dim > 0.001 {
            if baseBrightness == nil { baseBrightness = screen.brightness }
            let target = max(0.05, (baseBrightness ?? screen.brightness) * CGFloat(1 - dim))
            setBrightness = target
            screen.brightness = target
        } else if let base = baseBrightness {
            baseBrightness = nil
            setBrightness = nil
            screen.brightness = base
        }
    }

    /// You moved the brightness yourself: leave it there and stop managing it until next time.
    private func brightnessChanged() {
        guard let mine = setBrightness, abs(UIScreen.main.brightness - mine) > 0.02 else { return }
        baseBrightness = nil
        setBrightness = nil
    }

    // MARK: Battery meter

    private func batteryChanged() {
        let nowCharging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        if nowCharging != charging {
            charging = nowCharging
            if charging { endSegment() } else { beginSegment() }
        } else if !charging, segment != nil {
            refreshMeter()
        }
        update()
    }

    private func becameActive() {
        appActive = true
        beginSegment()
        update()
    }

    private func resigned() {
        appActive = false
        endSegment()
        applyBrightness()
    }

    private func beginSegment() {
        let state = UIDevice.current.batteryState
        charging = state == .charging || state == .full
        guard appActive, !charging, level >= 0 else { segment = nil; return }
        if segment == nil { segment = (level, Date()) }
    }

    private func endSegment() {
        guard let s = segment else { return }
        usedPercent += max(0, Double(s.level - level) * 100)
        usedSeconds += Date().timeIntervalSince(s.time)
        segment = nil
    }

    /// Folds the running part into the totals so the meter moves while you watch.
    func refreshMeter() {
        endSegment()
        beginSegment()
    }

    func resetMeter() {
        segment = nil
        usedPercent = 0
        usedSeconds = 0
        beginSegment()
    }

    /// "−6% in 52 min · about 7% an hour".
    var meterText: String {
        let mins = Int(usedSeconds / 60)
        let used = Int(usedPercent.rounded())
        if mins < 1 { return charging ? "Charging, not measured" : "Measuring…" }
        var s = "−\(used)% in \(mins) min"
        if usedSeconds >= 10 * 60 {
            let perHour = usedPercent / (usedSeconds / 3600)
            s += " · about \(Int(perHour.rounded()))% an hour"
        }
        if charging { s += " (charging now)" }
        return s
    }
}

/// Turns off SwiftUI animations for the whole app when Reduce Animations or Battery Saver is on.
struct PowerAnimations: ViewModifier {
    @ObservedObject private var power = Power.shared
    func body(content: Content) -> some View {
        content.transaction { t in
            if power.noAnimations {
                t.animation = nil
                t.disablesAnimations = true
            }
        }
    }
}
