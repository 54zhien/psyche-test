import AVFAudio
import CoreHaptics
import QuartzCore
import UIKit

/// Play at the point an interaction takes effect. Press highlights, view
/// updates and native switches/pickers don't need another feedback source.
@MainActor
enum PsycheHaptics {
    nonisolated static let settingsKey = "psyche.haptics.enabled"
    nonisolated static let defaultEnabled = true

    enum Cue {
        case selection, scrub, navigate, tap, snap, hold, stop
        case effort(index: Int, count: Int)
        case panel, swipeReady, send, reply
        case success, warning, error
    }

    static var canPlay: Bool {
        UIApplication.shared.applicationState == .active
            && (UserDefaults.standard.object(forKey: settingsKey) as? Bool ?? defaultEnabled)
    }

    private static let selection = UISelectionFeedbackGenerator()
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let notification = UINotificationFeedbackGenerator()
    private static var lastSwipeReady = -Double.infinity
    private static var lastScrub = -Double.infinity

    static func play(_ cue: Cue) {
        guard canPlay else { return }
        switch cue {
        case .selection:
            selection.selectionChanged()
        case .scrub:
            // Limit only continuous drags. Taps on neighbouring options stay independent.
            let now = CACurrentMediaTime()
            guard now - lastScrub >= 0.045 else { return }
            lastScrub = now
            selection.selectionChanged()
            selection.prepare()
        case let .effort(index, count):
            // Map each model's actual stops to the same soft-to-crisp range.
            // The two physical ends of the rail have slightly firmer stops.
            let rank = count > 1 ? Double(index) / Double(count - 1) : 0.5
            let slot = Int((rank * Double(effortSteps - 1)).rounded())
            let player = effortPlayers.indices.contains(slot) ? effortPlayers[slot] : nil
            if !playPattern(player) { rigid.impactOccurred(intensity: 0.72) }
        case .navigate:
            soft.impactOccurred(intensity: 0.42)
        case .tap:
            light.impactOccurred(intensity: 0.65)
        case .snap:
            rigid.impactOccurred(intensity: 0.48)
        case .hold:
            medium.impactOccurred()
        case .stop:
            rigid.impactOccurred(intensity: 0.85)
        case .panel:
            if !playPattern(panelPlayer) { soft.impactOccurred(intensity: 0.75) }
        case .swipeReady:
            // Avoid chatter when the finger hovers around the release line.
            let now = CACurrentMediaTime()
            guard now - lastSwipeReady > 0.12 else { return }
            lastSwipeReady = now
            medium.impactOccurred(intensity: 0.72)
        case .send:
            // A quick lift still feels like one gesture. Holding past the
            // threshold gives a distinct release at the start of the flight.
            guard CACurrentMediaTime() - lastSwipeReady > 0.10 else { return }
            if !playPattern(sendPlayer) { light.impactOccurred() }
        case .reply:
            soft.impactOccurred(intensity: 0.6)
        case .success:
            notification.notificationOccurred(.success)
        case .warning:
            notification.notificationOccurred(.warning)
        case .error:
            notification.notificationOccurred(.error)
        }
    }

    /// Pre-arm only for the next detent in a continuous gesture.
    static func prepareSelection() {
        guard canPlay else { return }
        selection.prepare()
    }

    static func prepareEffort() {
        guard effortPlayers.isEmpty, canPlay else { return }
        rigid.prepare()
    }

    // Prepare the short, silent patterns ahead of the gesture. No requests
    // are queued while the engine starts: a late tap feels like a second tap.
    private static let supportsPatterns = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    // Only the session ID crosses Core Haptics callbacks. A delayed callback
    // from a discarded engine must never affect its replacement.
    private static var engine: (id: UUID, value: CHHapticEngine)?
    private static var sendPlayer: CHHapticPatternPlayer?
    private static var panelPlayer: CHHapticPatternPlayer?
    private static let effortSteps = 5
    private static var effortPlayers: [CHHapticPatternPlayer] = []

    static func preparePatterns() {
        guard engine == nil, canPlay, supportsPatterns,
              let candidate = try? CHHapticEngine(audioSession: nil) else { return }
        let sessionID = UUID()
        engine = (sessionID, candidate)
        candidate.playsHapticsOnly = true
        candidate.isAutoShutdownEnabled = true
        candidate.resetHandler = {
            DispatchQueue.main.async {
                guard engine?.id == sessionID else { return }
                discardPatterns()
                preparePatterns()
            }
        }
        candidate.stoppedHandler = { reason in
            // Auto-shutdown wakes the engine on the next player request.
            guard reason != .idleTimeout else { return }
            DispatchQueue.main.async {
                guard engine?.id == sessionID else { return }
                discardPatterns()
            }
        }
        candidate.start { error in
            let started = error == nil
            DispatchQueue.main.async {
                guard let engine, engine.id == sessionID else { return }
                guard started, canPlay else { discardPatterns(); return }
                let candidate = engine.value
                do {
                    // Send releases sharply and fades. The panel starts round
                    // and gains definition as the glass expands into place.
                    sendPlayer = try player(on: candidate, events: [
                        pulse(0.62, sharpness: 0.78), pulse(0.19, sharpness: 0.24, at: 0.029)
                    ])
                    panelPlayer = try player(on: candidate, events: [
                        pulse(0.24, sharpness: 0.12), pulse(0.36, sharpness: 0.48, at: 0.052)
                    ])
                    effortPlayers = try (0..<effortSteps).map { step in
                        let edge = step == 0 || step == effortSteps - 1
                        let rank = Float(step) / Float(effortSteps - 1)
                        return try player(on: candidate, events: [
                            pulse(edge ? 0.42 : 0.33, sharpness: 0.20 + 0.56 * rank)
                        ])
                    }
                } catch {
                    discardPatterns()
                }
            }
        }
    }

    static func discardPatterns() {
        sendPlayer = nil
        panelPlayer = nil
        effortPlayers.removeAll()
        engine?.value.stop(completionHandler: nil)
        engine = nil
    }

    private static func pulse(_ intensity: Float, sharpness: Float, at time: TimeInterval = 0) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
        ], relativeTime: time)
    }

    private static func player(on engine: CHHapticEngine, events: [CHHapticEvent]) throws -> CHHapticPatternPlayer {
        let pattern = try CHHapticPattern(events: events, parameters: [])
        return try engine.makePlayer(with: pattern)
    }

    private static func playPattern(_ player: CHHapticPatternPlayer?) -> Bool {
        guard let player else {
            if supportsPatterns && engine == nil { DispatchQueue.main.async { preparePatterns() } }
            return false
        }
        do {
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            discardPatterns()
            DispatchQueue.main.async { preparePatterns() }
            return false
        }
    }
}
