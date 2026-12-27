import CoreHaptics
import UIKit

/// What the hand feels of the seal. There is one motor in the phone and it cannot be moved under
/// the finger, so the feeling of a knock at the fingertip is made the way a trackpad makes it:
/// the knock comes at the instant the pressure crosses a line, it is short and crisp, and it has
/// a fellow when the pressure comes back off. Nothing is felt between the knocks: a motor that
/// hums while the hand presses is felt as the phone shaking, not as paper.
///
/// Where there is no motor in the device (an iPad), the knocks go out with the place they
/// happened at, which is what lets a pen that has a motor of its own play them.
@MainActor
final class SealHaptics {
    enum Knock {
        /// The seal touching the paper, lightly.
        case touch
        /// It being pressed home, as if the paper gave under it.
        case sink
        /// The weight coming back off while it still stands on the paper.
        case rise
        /// It leaving the paper with its print made.
        case lift
        /// A pat on the paste.
        case pat

        fileprivate var feel: (intensity: Float, sharpness: Float) {
            switch self {
            case .touch: (0.4, 0.25)
            case .sink: (1, 0.5)
            case .rise: (0.55, 0.7)
            case .lift: (0.75, 0.9)
            case .pat: (0.6, 0.15)
            }
        }

        fileprivate var style: UIImpactFeedbackGenerator.FeedbackStyle {
            switch self {
            case .touch, .pat: .soft
            case .sink: .heavy
            case .rise, .lift: .rigid
            }
        }
    }

    /// How hard the hand presses, 0…1, when the seal is felt to go down; and how far it must
    /// ease off before it is felt to come back, lower, so a hand that wavers does not chatter.
    static let sinkAt: Float = 0.35
    static let riseAt: Float = 0.2

    // MARK: The motor

    private static let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private static var engine: CHHapticEngine?
    private static var running = false

    private static func made() -> CHHapticEngine? {
        guard supported else { return nil }
        if engine == nil, let new = try? CHHapticEngine() {
            new.playsHapticsOnly = true
            // The system stops it when the app leaves the screen; it is started again when wanted.
            new.stoppedHandler = { _ in Task { @MainActor in SealHaptics.running = false } }
            new.resetHandler = { Task { @MainActor in SealHaptics.running = false } }
            engine = new
        }
        return engine
    }

    /// The motor, started. Nil where there is none or it would not start.
    private static func live() -> CHHapticEngine? {
        guard let engine = made() else { return nil }
        if !running {
            guard (try? engine.start()) != nil else { return nil }
            running = true
        }
        return engine
    }

    /// A seal has been taken up: the motor is woken ahead of the first press.
    static func ready() {
        guard !running, let engine = made() else { return }
        engine.start { error in
            if error == nil { Task { @MainActor in SealHaptics.running = true } }
        }
    }

    /// The seal has been put down.
    static func rest() {
        engine?.stop()
        running = false
    }

    // MARK: Knocks

    private weak var view: UIView?
    private var generators: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]

    /// `view` is the one the touches land in: places given to `knock` are in it.
    init(view: UIView) {
        self.view = view
    }

    func knock(_ knock: Knock, at point: CGPoint) {
        let feel = knock.feel
        if let engine = Self.live(),
           let pattern = try? CHHapticPattern(events: [CHHapticEvent(eventType: .hapticTransient, parameters: [
               CHHapticEventParameter(parameterID: .hapticIntensity, value: feel.intensity),
               CHHapticEventParameter(parameterID: .hapticSharpness, value: feel.sharpness),
           ], relativeTime: 0)], parameters: []),
           let player = try? engine.makePlayer(with: pattern),
           (try? player.start(atTime: CHHapticTimeImmediate)) != nil {
            return
        }
        let generator = generator(knock.style)
        if #available(iOS 17.5, *) {
            generator.impactOccurred(intensity: CGFloat(feel.intensity), at: point)
        } else {
            generator.impactOccurred(intensity: CGFloat(feel.intensity))
        }
    }

    private func generator(_ style: UIImpactFeedbackGenerator.FeedbackStyle) -> UIImpactFeedbackGenerator {
        if let made = generators[style] { return made }
        let new: UIImpactFeedbackGenerator
        if #available(iOS 17.5, *), let view {
            new = UIImpactFeedbackGenerator(style: style, view: view)
        } else {
            new = UIImpactFeedbackGenerator(style: style)
        }
        generators[style] = new
        return new
    }

    // MARK: A press

    private var pressing = false
    private var down = false
    private var rose: TimeInterval = 0

    /// The seal comes down on the paper.
    func begin(at point: CGPoint) {
        pressing = true
        down = false
        rose = 0
        knock(.touch, at: point)
    }

    /// Moves the press on: `pressure` is 0…1.
    func press(_ pressure: Float, at point: CGPoint) {
        guard pressing else { return }
        if !down, pressure >= Self.sinkAt {
            down = true
            knock(.sink, at: point)
        } else if down, pressure <= Self.riseAt {
            down = false
            rose = ProcessInfo.processInfo.systemUptime
            knock(.rise, at: point)
        }
    }

    /// The seal lifts off, with its print made or not.
    func end(printed: Bool, at point: CGPoint) {
        guard pressing else { return }
        pressing = false
        // A hand that eases off as it lifts has just had its knock.
        if printed, ProcessInfo.processInfo.systemUptime - rose > 0.12 { knock(.lift, at: point) }
    }
}
