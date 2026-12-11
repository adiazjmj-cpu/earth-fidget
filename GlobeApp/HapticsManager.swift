import Foundation
import UIKit

/// Central haptics for the Globe fidget — matched to Andy's gizmo spec
/// (globe-rumble-spec-2026-12-08.md).
///
/// The rumble is NOT a continuous vibration. It is one single, very light
/// `soft` pulse, fired only occasionally while dragging: after 22pt of
/// accumulated Manhattan drag distance on the globe, never more often
/// than every 40ms. That sparse soft tick is the gentle "texture" feel —
/// the globe rolling under your finger in small ticks, not a shake.
///
/// Native equivalent per the spec: `UIImpactFeedbackGenerator` styles,
/// fired once. Never a sustained `CHHapticEngine` pattern (that layered
/// buzz is what felt violent — BUZZ BUZZ instead of a low pleasant tick).
///
/// Type mapping (gizmo → native):
/// - soft   → `.soft`   — drag rumble tick
/// - light  → `.light`  — any tap on the globe
/// - medium → `.medium` — a country is found / correct quiz answer
/// - heavy  → `.heavy`  — wrong quiz answer
/// - rigid  → `.rigid`  — kept for completeness
final class HapticsManager {

    // MARK: - Tunables (gizmo Rumble Intensity / Frequency defaults)

    /// 0...10, default 4. Higher = pulse after less drag distance.
    /// Gizmo formula: threshold = max(3, 34 - intensity * 3) points.
    /// Default 4 → 22pt.
    var rumbleIntensity: Double = 4

    /// 0...10, default 10 (corrected — was wrongly 4).
    /// Higher = pulses may fire more often.
    /// Gizmo formula: min interval = max(30, 320 - frequency * 28) ms.
    /// Default 10 → 40ms.
    var rumbleFrequency: Double = 10

    /// Rumble Enabled toggle, as in the gizmo. Gates the whole block.
    var rumbleEnabled: Bool = true

    /// Accumulated Manhattan drag distance (points) that triggers one tick.
    var rumbleDistanceThreshold: Double {
        max(3, 34 - rumbleIntensity * 3)
    }

    /// Minimum time between ticks.
    var rumbleMinimumInterval: TimeInterval {
        Double(max(30, 320 - rumbleFrequency * 28)) / 1000
    }

    // MARK: - Generators (one per gizmo type, prepared)

    private let softGenerator = UIImpactFeedbackGenerator(style: .soft)
    private let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let heavyGenerator = UIImpactFeedbackGenerator(style: .heavy)
    private let rigidGenerator = UIImpactFeedbackGenerator(style: .rigid)

    private var lastRumbleDate = Date.distantPast

    /// Called on the main thread every time a rumble tick fires, in the
    /// same block as the pulse. The globe view spawns a surface ripple
    /// at the finger's current spot — pulse and ripple always coincide.
    var onRumbleTick: (() -> Void)?

    /// Accumulated Manhattan drag distance since the last tick (points).
    private(set) var rumbleAccumulator: Double = 0

    init() {
        prepareAll()
    }

    private func prepareAll() {
        softGenerator.prepare()
        lightGenerator.prepare()
        mediumGenerator.prepare()
        heavyGenerator.prepare()
        rigidGenerator.prepare()
    }

    /// Warm the generators that a touch is about to need. Called
    /// synchronously on pointer-down, well before the first rumble
    /// threshold can be crossed, so the tick itself never waits on
    /// generator setup.
    func prepareForInteraction() {
        softGenerator.prepare()
        lightGenerator.prepare()
        mediumGenerator.prepare()
    }

    // MARK: - Transient taps

    /// A light tap. Fired on ANY globe tap, and on flag / re-centre /
    /// passport taps. Gizmo `light`.
    func playLight() {
        lightGenerator.impactOccurred()
        lightGenerator.prepare()
    }

    /// A medium tap. Fired when a country is actually found under a tap,
    /// and on a correct quiz answer. Gizmo `medium`.
    func playMedium() {
        mediumGenerator.impactOccurred()
        mediumGenerator.prepare()
    }

    /// A heavy tap. Fired on a wrong quiz answer. Gizmo `heavy`.
    func playHeavy() {
        heavyGenerator.impactOccurred()
        heavyGenerator.prepare()
    }

    /// Gizmo `rigid`, kept for completeness.
    func playRigid() {
        rigidGenerator.impactOccurred()
        rigidGenerator.prepare()
    }

    /// Correct-answer pair: medium now, then a light tap 150 ms later.
    func playCorrect() {
        playMedium()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.playLight()
        }
    }

    /// Wrong-answer: a single heavy tap.
    func playWrong() {
        playHeavy()
    }

    // MARK: - Drag rumble (one soft tick, distance-gated)

    /// Call on every drag move with the Manhattan distance
    /// (`|dx| + |dy|`, points) moved since the last call, ONLY while the
    /// finger is on the Earth. When the accumulated distance passes the
    /// threshold *and* enough time has passed since the last tick, one
    /// soft pulse fires (with its ripple) and the accumulator resets —
    /// another full threshold of travel is needed for the next tick.
    func addDragDistance(_ distance: Double) {
        guard rumbleEnabled else { return }
        rumbleAccumulator += distance
        maybeRumble()
    }

    /// Call when the finger leaves the globe, on pointer-down, and on
    /// pointer-up: no pulse is ever banked up off-globe.
    func resetRumble() {
        rumbleAccumulator = 0
    }

    private func maybeRumble() {
        guard rumbleAccumulator >= rumbleDistanceThreshold else { return }
        let now = Date()
        guard now.timeIntervalSince(lastRumbleDate) >= rumbleMinimumInterval else { return }
        lastRumbleDate = now
        rumbleAccumulator = 0
        // One single soft pulse, fired synchronously in the pan
        // gesture handler — no queue hop between threshold crossing
        // and the impact. Re-prepare immediately for the next tick.
        softGenerator.impactOccurred()
        softGenerator.prepare()
        onRumbleTick?()
    }
}
