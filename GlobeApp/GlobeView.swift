import SwiftUI
import SceneKit
import simd

/// The interactive globe view: a SceneKit view wrapped for SwiftUI.
///
/// Gestures (matching Andy's gizmo exactly — see
/// `globe-drag-spec-2026-12-08.md`):
/// - **Tap** — a single-pointer gesture with under 6 pt of Manhattan
///   travel, never multi-touch. Raycasts against the sphere, converts
///   the hit to lat/lon, picks the country, highlights it, flies it to
///   the front, and reports it to SwiftUI. Light haptic on any globe
///   tap, medium only when a country is found.
/// - **Drag** — yaw/pitch Euler rotation of the one globe node (earth,
///   borders, ripples, stars and Milky Way all inside it, so the sky
///   turns with the planet; the atmosphere stays in the scene root).
///   `yaw += dx * 0.005`, `pitch = clamp(pitch + dy * 0.005, -1.3, 1.3)`
///   so the poles can be approached but never flipped over. Release
///   inertia replays the last drag delta, decaying 0.94 per frame.
///   The soft rumble tick fires while the finger is on the Earth;
///   dragging off the globe resets it.
/// - **Pinch** — only zooms: a target camera distance clamped to
///   1.15...6.0, eased toward every frame. No rotation, rumble, or tap
///   during a pinch.
///
/// Rotation state is yaw/pitch (radians), composed as
/// `Rx(pitch) * Ry(yaw)` — the gizmo's Three.js XYZ Euler order — and
/// applied to `globeNode.simdOrientation`. Positive yaw moves the
/// front surface right and positive pitch moves it down, so the
/// surface follows the finger; the north pole stays at x = 0 (no
/// roll). Fly-to targets yaw = -lon, pitch = clamp(lat), which brings
/// that lat/lon to the front (+Z).
struct GlobeView: UIViewRepresentable {

    var borderData: BorderData
    var haptics: HapticsManager
    /// Settings: full 8K Milky Way sky (default off = 4096 runtime
    /// copy for smooth dragging). Live-swapped via updateUIView.
    var full8kSky: Bool = false
    /// Current app mode; taps only select in Explore (gizmo
    /// `onTapRef` returns early outside explore).
    var mode: AppMode = .explore
    /// False once Remove Ads is purchased: start zoom returns
    /// from banner 5.1 to 4.5 and layout offset is removed by
    /// the caller.
    var bannerVisible: Bool = true
    /// Command bridge so SwiftUI overlays can fly to a country,
    /// clear the highlight, set the learn offset, and drive the
    /// globe from inside the learn window.
    var bridge: GlobeBridge

    /// Called whenever the selection changes (a country, or nil for
    /// ocean / deselect). Delivered on the main thread.
    var onCountrySelected: (Country?) -> Void
    /// Learn Flags: tap empty space hides quiz; tap/drag Earth shows it.
    var onQuizEmptySpaceTap: () -> Void = {}
    var onQuizEarthInteraction: () -> Void = {}
    var onAutopilotChanged: (Bool) -> Void = { _ in }
    var onAutopilotCountry: (Country) -> Void = { _ in }

    func makeUIView(context: Context) -> SCNView {
        let scnView = SCNView()
        context.coordinator.mode = mode
        context.coordinator.attach(view: scnView)
        bridge.coordinator = context.coordinator
        context.coordinator.onAutopilotChanged = onAutopilotChanged
        context.coordinator.onAutopilotCountry = onAutopilotCountry
        scnView.scene = context.coordinator.scene.scene
        scnView.backgroundColor = .black
        scnView.allowsCameraControl = false
        scnView.delegate = context.coordinator
        scnView.preferredFramesPerSecond = 60
        scnView.antialiasingMode = .multisampling2X
        scnView.isJitteringEnabled = false
        scnView.isPlaying = true

        // One pointer recogniser does both tap (< 6 pt Manhattan)
        // and drag, exactly like the gizmo's single-pointer
        // handling. It must NOT be a UIPanGestureRecognizer: a pan
        // never begins for a stationary tap (touch down/up with no
        // drag goes .possible -> .failed), so taps — and therefore
        // country labels — would almost never fire. This recogniser
        // reports down/move/up immediately, like pointer events.
        let pointer = GlobePointerGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePointer(_:)))
        pointer.delegate = context.coordinator
        scnView.addGestureRecognizer(pointer)

        let pinch = UIPinchGestureRecognizer(target: context.coordinator,
                                             action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = context.coordinator
        scnView.addGestureRecognizer(pinch)

        // Two-finger pan (Andy 2026-12-08): move the globe on
        // screen in both modes, clamped so it can never be lost.
        let twoFingerPan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.delegate = context.coordinator
        scnView.addGestureRecognizer(twoFingerPan)

        return scnView
    }

    func updateUIView(_ scnView: SCNView, context: Context) {
        // Push the Settings sky choice down for a live texture swap.
        // Selection highlight is driven by the coordinator through
        // `select(country:)` / `clearSelection()`.
        context.coordinator.setFull8kSky(full8kSky)
        context.coordinator.setBannerVisible(bannerVisible)
        context.coordinator.mode = mode
        bridge.coordinator = context.coordinator
        context.coordinator.onAutopilotChanged = onAutopilotChanged
        context.coordinator.onAutopilotCountry = onAutopilotCountry
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(borderData: borderData, haptics: haptics,
                    full8kSky: full8kSky,
                    bannerVisible: bannerVisible,
                    onCountrySelected: onCountrySelected,
                    onQuizEmptySpaceTap: onQuizEmptySpaceTap,
                    onQuizEarthInteraction: onQuizEarthInteraction)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, SCNSceneRendererDelegate, UIGestureRecognizerDelegate {

        let scene: GlobeScene
        let borderData: BorderData
        let haptics: HapticsManager
        let onCountrySelected: (Country?) -> Void
        let onQuizEmptySpaceTap: () -> Void
        let onQuizEarthInteraction: () -> Void
        private let ripples: RippleManager
        var mode: AppMode = .explore
        private weak var scnView: SCNView?

        func attach(view: SCNView) { scnView = view }

        // Yaw/pitch rotation state (radians), gizmo model.
        /// Initial yaw 0.8 rad (gizmo opening view): front-centre
        /// longitude is -yaw, so this opens on the Americas/
        /// Atlantic (centre ~46W), pitch 0, north up.
        private var yaw: Double = 0.8
        private var pitch: Double = 0
        /// Release inertia: the last drag delta x 0.005, replayed per
        /// frame with 0.94-per-frame decay (gizmo `velY` / `velX`).
        private var velYaw: Double = 0
        private var velPitch: Double = 0

        // Fly-to state.
        private var flyTargetYaw: Double?
        private var flyTargetPitch: Double?

        // MARK: Autopilot state (Andy 2026-12-09)
        /// Random-permutation flight: arc up to the app's starting
        /// height between countries, descend to a zoom framing
        /// each country's borders, dwell briefly, repeat. Any
        /// touch stops it.
        private(set) var autopilotRunning = false
        var onAutopilotChanged: ((Bool) -> Void)?
        var onAutopilotCountry: ((Country) -> Void)?
        private var autopilotQueue: [Country] = []
        private var autopilotIndex = 0
        private enum AutopilotPhase { case travel, dwell }
        private var autopilotPhase: AutopilotPhase = .travel
        private var autopilotPhaseTime: TimeInterval = 0
        private var autopilotPhaseDuration: TimeInterval = 3
        private var legFromYaw = 0.0, legFromPitch = 0.0
        private var legToYaw = 0.0, legToPitch = 0.0
        private var legFromZoom = 5.1, legToZoom = 5.1
        /// Framing centre/zoom per country name, computed once.
        private var framingCache: [String: (centre: GeoCoordinate, zoom: Double)] = [:]
        /// The app's starting camera height (banner 5.1 / no-banner 4.5).
        private var cruiseZoom: Double { bannerVisible ? 5.1 : 4.5 }

        // Pinch zoom: target camera distance, eased toward per frame.
        private var camZ: Double = 5.1 // banner mode: start zoomed out more (Andy 2026-12-08)
        private var bannerVisible = true

        /// Entitlement change: scale current zoom between banner
        /// start 5.1 and no-banner start 4.5, preserving the
        /// user's relative pinch zoom.
        func setBannerVisible(_ visible: Bool) {
            guard visible != bannerVisible else { return }
            bannerVisible = visible
            camZ = max(1.15, min(6.0,
                camZ * (visible ? 5.1 / 4.5 : 4.5 / 5.1)))
        }

        // Interaction state.
        private var isDragging = false
        /// True once a second finger has joined the current gesture;
        /// suppresses tap selection for that gesture (gizmo
        /// `multiTouch`).
        private var gestureBecameMultiTouch = false
        /// Starts expired so idle auto-rotate runs from the first
        /// frame at launch; after any interaction the 5 s gate
        /// applies (gizmo behaviour).
        private var lastInteraction = Date.distantPast
        private var panStartLocation: CGPoint = .zero
        /// Manhattan travel |dx| + |dy| (gizmo `moved`).
        private var panTotalMovement: Double = 0
        /// Two-finger pan offset (world units), clamped ±0.6 so
        /// the globe always stays findable on screen.
        private var panOffset = CGPoint.zero
        private var lastEmptyTapTime: Date?
        private var lastPanLocation: CGPoint = .zero
        private var lastFrameTime: TimeInterval?
        /// Coalesces main-queue ripple updates (see renderer loop).
        private var rippleUpdateScheduled = false
        private let rippleScheduleLock = NSLock()

        /// Drag scale: radians per point (gizmo 0.005).
        private static let dragScale = 0.005
        /// Pitch clamp, radians (~74 degrees; poles never flip).
        private static let maxPitch = 1.3
        /// Seconds of idleness before slow auto-rotate resumes.
        private static let idleAutoRotateDelay: TimeInterval = 5
        /// Idle spin per 60 fps frame (gizmo 0.0008 * spinSpeed, 1).
        private static let idleSpinPerFrame = 0.0008

        init(borderData: BorderData, haptics: HapticsManager,
             full8kSky: Bool = false,
             bannerVisible: Bool = true,
             onCountrySelected: @escaping (Country?) -> Void,
             onQuizEmptySpaceTap: @escaping () -> Void = {},
             onQuizEarthInteraction: @escaping () -> Void = {}) {
            self.borderData = borderData
            self.haptics = haptics
            self.onCountrySelected = onCountrySelected
            self.onQuizEmptySpaceTap = onQuizEmptySpaceTap
            self.onQuizEarthInteraction = onQuizEarthInteraction
            self.scene = GlobeScene(borderData: borderData,
                                    full8kSky: full8kSky)
            self.ripples = RippleManager(parent: scene.rippleParent)
            self.bannerVisible = bannerVisible
            self.camZ = bannerVisible ? 5.1 : 4.5
            super.init()
            // Spawn a ripple on every rumble tick, at the finger's
            // current spot — the gizmo spawns ripples on rumble ticks.
            haptics.onRumbleTick = { [weak self] in
                self?.spawnRippleAtLastTouch()
            }
            // Opening view: Americas/Atlantic, north up.
            applyRotation()
        }

        /// Settings toggle: live-swap the sky texture. Rotation,
        /// selection and camera state are not touched.
        func setFull8kSky(_ enabled: Bool) {
            scene.setSkyTexture(full8k: enabled)
        }

        // MARK: - Gestures

        @objc func handlePointer(_ recognizer: GlobePointerGestureRecognizer) {
            guard let view = recognizer.view as? SCNView else { return }
            let location = recognizer.currentLocation

            switch recognizer.phase {
            case .began:
                stopAutopilot()
                isDragging = true
                gestureBecameMultiTouch = false
                lastInteraction = Date()
                cancelFlyTo()
                velYaw = 0
                velPitch = 0
                panStartLocation = location
                lastPanLocation = location
                panTotalMovement = 0
                haptics.resetRumble()
                haptics.prepareForInteraction()
                // Pointer-down ripple, if the finger is on the Earth.
                // (No haptic here; the tap haptic is separate.)
                if let local = globeLocalPoint(at: location, in: view) {
                    let coordinate = latLon(from: local)
                    lastTouchCoordinate = coordinate
                    ripples.spawn(latitude: coordinate.latitude,
                                  longitude: coordinate.longitude)
                }

            case .changed:
                let dx = Double(location.x - lastPanLocation.x)
                let dy = Double(location.y - lastPanLocation.y)
                lastPanLocation = location
                panTotalMovement += abs(dx) + abs(dy)
                lastInteraction = Date()

                // A second finger turned this into a pinch: no
                // rotation, rumble, or ripple from the pan.
                guard !gestureBecameMultiTouch else {
                    haptics.resetRumble()
                    return
                }

                // Gizmo drag: direct deltas x 0.005, pitch clamped.
                // Positive yaw moves the surface right, positive
                // pitch moves it down — the surface follows the
                // finger.
                yaw += dx * Coordinator.dragScale
                pitch = max(-Coordinator.maxPitch,
                            min(Coordinator.maxPitch,
                                pitch + dy * Coordinator.dragScale))
                applyRotation()

                // Inertia velocity is simply the last delta (gizmo
                // velY/velX), replayed after release.
                velYaw = dx * Coordinator.dragScale
                velPitch = dy * Coordinator.dragScale

                // Drag rumble, only while the finger is on the Earth.
                // Distance accumulates as |dx| + |dy|, matching the
                // gizmo; the ripple spawns in the same tick.
                if let local = globeLocalPoint(at: location, in: view) {
                    lastTouchCoordinate = latLon(from: local)
                    haptics.addDragDistance(abs(dx) + abs(dy))
                    if mode == .quiz && panTotalMovement >= 6 {
                        DispatchQueue.main.async { [weak self] in
                            self?.onQuizEarthInteraction()
                        }
                    }
                } else {
                    haptics.resetRumble()
                }

            case .multiTouch:
                // A second finger joined: pinch takes over. Suppress
                // tap/rotation/rumble for the rest of this gesture.
                gestureBecameMultiTouch = true
                velYaw = 0
                velPitch = 0
                haptics.resetRumble()
                lastInteraction = Date()

            case .ended, .cancelled:
                isDragging = false
                lastInteraction = Date()
                haptics.resetRumble()

                // Tap only if single-pointer, never multi-touch, and
                // under 6 pt of Manhattan travel (gizmo `moved < 6`).
                // Pick at the lift-off point, where the finger
                // actually is.
                if recognizer.phase == .ended
                    && !gestureBecameMultiTouch && panTotalMovement < 6 {
                    velYaw = 0
                    velPitch = 0
                    handleTap(at: location, in: view)
                } else if gestureBecameMultiTouch {
                    // Pinch ended the gesture: no tap, no fling.
                    velYaw = 0
                    velPitch = 0
                }
                // Otherwise velYaw/velPitch keep the last drag delta
                // and the frame loop replays them as inertia.
                gestureBecameMultiTouch = false
            }
        }

        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .began:
                stopAutopilot()
                // Two fingers: pinch mode. Suppress tap/rotation/
                // rumble for the rest of this gesture.
                gestureBecameMultiTouch = true
                velYaw = 0
                velPitch = 0
                haptics.resetRumble()
                lastInteraction = Date()
            case .changed:
                // Fingers apart (scale > 1) zooms in: target distance
                // shrinks. Equivalent to the gizmo's
                // camZ *= pinchDist / d, clamped 1.15...6. The frame
                // loop eases the camera toward camZ.
                camZ = max(1.15, min(6.0, camZ / Double(recognizer.scale)))
                recognizer.scale = 1
                lastInteraction = Date()
            case .ended, .cancelled:
                lastInteraction = Date()
                if !isDragging {
                    gestureBecameMultiTouch = false
                }
            default:
                break
            }
        }

        @objc func handleTwoFingerPan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                stopAutopilot()
                gestureBecameMultiTouch = true
                velYaw = 0; velPitch = 0
                haptics.resetRumble()
                lastInteraction = Date()
            case .changed:
                let t = recognizer.translation(in: view)
                recognizer.setTranslation(.zero, in: view)
                let scale = 0.004 * camZ / 5.1
                panOffset.x = max(-0.6, min(0.6,
                    panOffset.x + t.x * scale))
                panOffset.y = max(-0.6, min(0.6,
                    panOffset.y - t.y * scale))
                let panPosition = SCNVector3(
                    Float(panOffset.x), Float(panOffset.y), 0)
                scene.globeNode.position = panPosition
                // Atmosphere is scene-level (does not rotate), but
                // must pan with the globe or the halo detaches.
                scene.atmosphereNode.position = panPosition
                lastInteraction = Date()
            case .ended, .cancelled:
                lastInteraction = Date()
            default:
                break
            }
        }

        // Allow pan + pinch at the same time (two-finger pinch while
        // a one-finger drag is in flight is a no-op for the pan anyway,
        // because the pan is capped at one touch).
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        // MARK: - Tap

        /// Snap a two-finger-panned globe back to exact screen
        /// centre: pan offset zero AND any camera learn-window
        /// offset cleared, so nothing else can hold the Earth
        /// off-centre (Andy 2026-12-10: double-tap on a 16 Pro
        /// Max left it shifted right).
        private func recentreGlobe() {
            panOffset = .zero
            scene.globeNode.position = SCNVector3(0, 0, 0)
            scene.atmosphereNode.position = SCNVector3(0, 0, 0)
            scene.clearLearnFocusOffset()
        }

        /// Double-tap ocean/empty space recentres a panned globe
        /// (Andy 2026-12-08). Both ocean and empty-space taps
        /// count toward the pair: previously only empty-space
        /// taps were timed, so ocean-then-empty (easy when the
        /// panned globe fills most of a big screen) never
        /// recentred and the Earth stayed shifted.
        /// Returns true if this tap completed a double-tap and
        /// the globe was recentred.
        private func checkDoubleTapRecentre() -> Bool {
            let now = Date()
            if let last = lastEmptyTapTime,
               now.timeIntervalSince(last) < 0.4 {
                recentreGlobe()
                lastEmptyTapTime = nil
                return true
            }
            lastEmptyTapTime = now
            return false
        }

        private func handleTap(at location: CGPoint, in view: SCNView) {
            guard let local = globeLocalPoint(at: location, in: view) else {
                if checkDoubleTapRecentre() { return }
                // Andy 2026-12-08: single-tap empty space in
                // Explore hides selector + label (fidget-only).
                // No haptic/ripple off-globe.
                if mode == .explore {
                    DispatchQueue.main.async { [weak self] in
                        self?.onCountrySelected(nil)
                    }
                } else if mode == .quiz {
                    DispatchQueue.main.async { [weak self] in
                        self?.onQuizEmptySpaceTap()
                    }
                }
                return
            }
            // Light haptic on ANY globe tap.
            haptics.playLight()
            // No extra ripple here: pointer-down already spawned one.

            // Quiz mode: globe taps never select (gizmo onTapRef is
            // explore-only); the light haptic above still fires.
            if mode == .quiz {
                // A panned globe can still be double-tap
                // recentred from ocean in quiz; when not panned,
                // leave the learn-window offset alone.
                if panOffset != .zero {
                    _ = checkDoubleTapRecentre()
                }
                DispatchQueue.main.async { [weak self] in
                    self?.onQuizEarthInteraction()
                }
                return
            }
            guard mode == .explore else { return }
            let coordinate = latLon(from: local)
            if let country = borderData.country(at: coordinate) {
                // Medium haptic only when a country is found.
                haptics.playMedium()
                select(country: country)
            } else {
                // Ocean: clear the selection, no country found.
                // Ocean taps also count toward double-tap
                // recentre (see checkDoubleTapRecentre).
                _ = checkDoubleTapRecentre()
                clearSelection()
            }
        }

        /// Highlights a country, flies it to the front, and reports it.
        func select(country: Country) {
            flyToCountry(country, style: .explore)
            DispatchQueue.main.async { [weak self] in
                self?.onCountrySelected(country)
            }
        }

        /// Highlight + fly to a country without reporting a
        /// selection (quiz answer, flag re-centre taps).
        func flyToCountry(_ country: Country, style: HighlightStyle) {
            scene.setHighlight(country: country, borderData: borderData,
                               style: style)
            let centroid = country.centroid
            flyTo(latitude: centroid.latitude,
                  longitude: centroid.longitude)
        }

        /// Clear highlight only (mode switch, new question, popup
        /// close is handled by SwiftUI state + this).
        func clearHighlight() {
            scene.clearHighlight()
        }

        func setLearnFocusOffset(px: Double, py: Double,
                                 viewWidth: Double, viewHeight: Double) {
            scene.setLearnFocusOffset(px: px, py: py,
                                      viewWidth: viewWidth,
                                      viewHeight: viewHeight)
        }

        func clearLearnFocusOffset() {
            scene.clearLearnFocusOffset()
        }

        /// Learn-window drag: same 0.005 factor and pitch clamp as
        /// the main canvas drag (gizmo `dragBy`).
        func dragBy(dx: Double, dy: Double) {
            cancelFlyTo()
            yaw += dx * Coordinator.dragScale
            pitch = max(-Coordinator.maxPitch,
                        min(Coordinator.maxPitch,
                            pitch + dy * Coordinator.dragScale))
            velYaw = dx * Coordinator.dragScale
            velPitch = dy * Coordinator.dragScale
            lastInteraction = Date()
            applyRotation()
        }

        /// Learn-window pinch: gizmo `zoomBy(lastDist / d)`, same
        /// camZ clamp. Ratio > 1 zooms out.
        func zoomBy(ratio: Double) {
            camZ = max(1.15, min(6.0, camZ * ratio))
            lastInteraction = Date()
        }

        /// Clears the highlight and the SwiftUI card.
        func clearSelection() {
            scene.clearHighlight()
            DispatchQueue.main.async { [weak self] in
                self?.onCountrySelected(nil)
            }
        }

        // MARK: - Raycast (analytic ray–sphere, not node hit-testing)

        private var lastTouchCoordinate: GeoCoordinate?

        private func spawnRippleAtLastTouch() {
            if let coordinate = lastTouchCoordinate {
                ripples.spawn(latitude: coordinate.latitude,
                              longitude: coordinate.longitude)
            }
        }

        /// The point where a screen tap/drag hits the globe, in the globe
        /// node's local coordinates — or nil if the ray misses the Earth.
        /// Done analytically (ray vs unit sphere) so it never depends on
        /// which node the hit-test happens to name.
        private func globeLocalPoint(at location: CGPoint, in view: SCNView) -> SCNVector3? {
            // Ray in world space: unproject the screen point at z=0 and z=1.
            let near = view.unprojectPoint(SCNVector3(Float(location.x), Float(location.y), 0))
            let far = view.unprojectPoint(SCNVector3(Float(location.x), Float(location.y), 1))
            let globe = scene.globeNode
            // Into globe-local space (the globe is rotated; the texture
            // and the country data live in local coordinates).
            let originLocal = globe.convertPosition(near, from: nil)
            let farLocal = globe.convertPosition(far, from: nil)
            var direction = SCNVector3(farLocal.x - originLocal.x,
                                       farLocal.y - originLocal.y,
                                       farLocal.z - originLocal.z)
            let length = sqrt(direction.x * direction.x + direction.y * direction.y + direction.z * direction.z)
            guard length > 0 else { return nil }
            direction = SCNVector3(direction.x / length, direction.y / length, direction.z / length)

            // Ray–sphere: |O + tD|^2 = 1. Near hit only; far-side hits
            // (behind the globe) are rejected.
            let ox = Double(originLocal.x), oy = Double(originLocal.y), oz = Double(originLocal.z)
            let dx = Double(direction.x), dy = Double(direction.y), dz = Double(direction.z)
            let b = ox * dx + oy * dy + oz * dz
            let c = ox * ox + oy * oy + oz * oz - 1
            let discriminant = b * b - c
            guard discriminant >= 0 else { return nil }
            let t = -b - sqrt(discriminant)
            guard t > 0 else { return nil }
            let hit = SCNVector3(Float(ox + t * dx),
                                 Float(oy + t * dy),
                                 Float(oz + t * dz))

            // Gizmo antipode guards (globe-antipode-guards-spec):
            // both must pass before this counts as touching Earth.
            // This is the single gate for tap picking, pointer-down
            // ripple spawn, and the drag-rumble gate (the gizmo's
            // `isTouchingEarth`), so off-globe / far-side / limb
            // touches produce no pick, no ripple, and no rumble.
            // Drag rotation itself is unaffected.
            let cameraLocal = globe.convertPosition(
                scene.cameraNode.worldPosition, from: nil)
            guard isTouchingEarth(
                hitLocal: hit,
                cameraLocal: cameraLocal,
                cameraDistance: Double(scene.cameraNode.position.z))
            else { return nil }
            return hit
        }

        /// The gizmo's two far-side guards, exactly as spec'd.
        /// Either alone rejects a far-side (antipode) tap; together
        /// they also reject taps right on the limb.
        ///
        /// Guard 1 — surface-normal test: reject if
        /// `dot(normalize(hit), normalize(camera - hit)) <= 0`.
        /// Near side the normal points toward the camera (dot > 0);
        /// far side it points away (dot <= 0).
        ///
        /// Guard 2 — solid-globe limb test: haversine angular
        /// distance from the hit lat/lon to the sub-camera lat/lon
        /// (the point directly under the camera) must not exceed
        /// `acos(min(1, 1 / cameraDistance)) - 0.04` rad, the
        /// angular radius of the visible disc minus a 0.04 rad
        /// safety margin. `cameraDistance` is the camera's actual
        /// current z distance (eased value, not the pinch target).
        ///
        /// Computed in globe-local space; the globe node is
        /// rotation-only, so the dot product and angles are the
        /// same as in world space.
        private func isTouchingEarth(hitLocal: SCNVector3,
                                     cameraLocal: SCNVector3,
                                     cameraDistance: Double) -> Bool {
            guard cameraDistance > 0 else { return false }
            let hx = Double(hitLocal.x)
            let hy = Double(hitLocal.y)
            let hz = Double(hitLocal.z)
            let hitLength = sqrt(hx * hx + hy * hy + hz * hz)
            guard hitLength > 0 else { return false }
            let nx = hx / hitLength
            let ny = hy / hitLength
            let nz = hz / hitLength
            var tx = Double(cameraLocal.x) - hx
            var ty = Double(cameraLocal.y) - hy
            var tz = Double(cameraLocal.z) - hz
            let toCamLength = sqrt(tx * tx + ty * ty + tz * tz)
            guard toCamLength > 0 else { return false }
            tx /= toCamLength
            ty /= toCamLength
            tz /= toCamLength
            // Guard 1: normal must face the camera.
            guard nx * tx + ny * ty + nz * tz > 0 else { return false }

            // Guard 2: hit must lie inside the visible disc
            // (minus the 0.04 rad limb margin).
            let hit = latLon(from: hitLocal)
            let sub = latLon(from: cameraLocal)
            let lat1 = hit.latitude * .pi / 180
            let lat2 = sub.latitude * .pi / 180
            let dLon = atan2(
                sin((sub.longitude - hit.longitude) * .pi / 180),
                cos((sub.longitude - hit.longitude) * .pi / 180))
            let a = pow(sin((lat2 - lat1) / 2), 2)
                + cos(lat1) * cos(lat2) * pow(sin(dLon / 2), 2)
            let angDist = 2 * atan2(sqrt(a), sqrt(max(0, 1 - a)))
            let maxVis = acos(min(1, 1 / cameraDistance)) - 0.04
            return angDist <= maxVis
        }

        // MARK: - Fly-to

        private func flyTo(latitude: Double, longitude: Double) {
            // Gizmo flyToRec: target yaw = -lon, pitch = lat clamped.
            // With R = Rx(pitch) * Ry(yaw) this brings the lat/lon to
            // the front (+Z) with north up.
            flyTargetYaw = -longitude * .pi / 180
            flyTargetPitch = max(-Coordinator.maxPitch,
                                 min(Coordinator.maxPitch,
                                     latitude * .pi / 180))
            velYaw = 0
            velPitch = 0
            lastInteraction = Date()
        }

        private func cancelFlyTo() {
            flyTargetYaw = nil
            flyTargetPitch = nil
        }

        // MARK: - Autopilot (Andy 2026-12-09)

        /// Begin a truly random flight. The order is a random
        /// permutation: Fisher-Yates shuffle driven by
        /// SystemRandomNumberGenerator, iOS's CSPRNG fed by the
        /// OS entropy pool (arc4random_buf). No duplicates within
        /// a flight, and with ~257 countries there are 257!
        /// possible orders, so no two flights are alike. When the
        /// permutation is exhausted a fresh one is shuffled.
        func beginAutopilot() {
            var rng = SystemRandomNumberGenerator()
            autopilotQueue = borderData.countries
                .filter { $0.name != "Antarctica" }
                .shuffled(using: &rng)
            guard !autopilotQueue.isEmpty else { return }
            autopilotIndex = 0
            framingCache.removeAll()
            // Recentre first (Andy 2026-12-09): if the player
            // two-finger panned, the framed country would sit
            // shifted/distorted off-centre. Snap back while the
            // Settings sheet is still dismissing.
            panOffset = .zero
            scene.globeNode.position = SCNVector3(0, 0, 0)
            scene.atmosphereNode.position = SCNVector3(0, 0, 0)
            autopilotRunning = true
            // Centre the country above the bottom label card.
            if let bounds = scnView?.bounds {
                setLearnFocusOffset(px: 0, py: -70,
                                    viewWidth: Double(bounds.width),
                                    viewHeight: Double(bounds.height))
            }
            cancelFlyTo()
            velYaw = 0; velPitch = 0
            startAutopilotLeg()
            DispatchQueue.main.async { [weak self] in
                self?.onAutopilotChanged?(true)
            }
        }

        func stopAutopilot() {
            guard autopilotRunning else { return }
            autopilotRunning = false
            clearLearnFocusOffset()
            lastInteraction = Date()
            DispatchQueue.main.async { [weak self] in
                self?.onAutopilotChanged?(false)
            }
        }

        /// One leg: from wherever we are, arc up to the starting
        /// height (cruiseZoom) mid-flight, then descend to the
        /// zoom framing the next country's borders.
        private func startAutopilotLeg() {
            if autopilotIndex >= autopilotQueue.count {
                var rng = SystemRandomNumberGenerator()
                autopilotQueue.shuffle(using: &rng)
                autopilotIndex = 0
            }
            let country = autopilotQueue[autopilotIndex]
            autopilotIndex += 1
            let frame = framing(for: country)
            DispatchQueue.main.async { [weak self] in
                self?.onAutopilotCountry?(country)
            }
            scene.setHighlight(country: country,
                               borderData: borderData, style: .autopilot)
            legFromYaw = yaw; legFromPitch = pitch
            legFromZoom = camZ
            legToYaw = -frame.centre.longitude * .pi / 180
            legToPitch = max(-Coordinator.maxPitch,
                             min(Coordinator.maxPitch,
                                 frame.centre.latitude * .pi / 180))
            legToZoom = frame.zoom
            // Duration grows with angular distance, 2.4...4.2 s.
            let dyaw = atan2(sin(legToYaw - legFromYaw),
                             cos(legToYaw - legFromYaw))
            let dist = sqrt(dyaw * dyaw
                            + pow(legToPitch - legFromPitch, 2))
            autopilotPhaseDuration = 2.4 + min(1.8, dist * 0.6)
            autopilotPhaseTime = 0
            autopilotPhase = .travel
        }

        /// Centre + camera distance framing a country's borders.
        /// Uses the largest polygon (mainland) so overseas
        /// territories don't blow the frame out (France, USA).
        /// Zoom solves atan(sin r / (d - cos r)) = 20 degrees for
        /// border angular radius r, inside the 45-degree FOV,
        /// clamped to the pinch range and never above cruise.
        private func framing(for country: Country)
            -> (centre: GeoCoordinate, zoom: Double) {
            if let cached = framingCache[country.name] { return cached }
            let mainland = country.polygons.max {
                $0.reduce(0) { $0 + $1.count }
                    < $1.reduce(0) { $0 + $1.count }
            } ?? []
            var x = 0.0, y = 0.0, z = 0.0, count = 0.0
            for ring in mainland {
                for point in ring {
                    let v = vector3(latitude: point.latitude,
                                    longitude: point.longitude, radius: 1)
                    x += Double(v.x); y += Double(v.y); z += Double(v.z)
                    count += 1
                }
            }
            guard count > 0 else {
                return (country.centroid, cruiseZoom)
            }
            let len = sqrt(x * x + y * y + z * z)
            let centreVec = (x / len, y / len, z / len)
            let centre = latLon(from: SCNVector3(
                Float(centreVec.0), Float(centreVec.1),
                Float(centreVec.2)))
            var radius = 0.0
            for ring in mainland {
                for point in ring {
                    let v = vector3(latitude: point.latitude,
                                    longitude: point.longitude, radius: 1)
                    let dot = max(-1, min(1,
                        centreVec.0 * Double(v.x)
                        + centreVec.1 * Double(v.y)
                        + centreVec.2 * Double(v.z)))
                    radius = max(radius, acos(dot))
                }
            }
            // Frame for the NARROW axis (Andy 2026-12-09:
            // autopilot zoom was cutting countries off).
            // Portrait phone: horizontal half-FOV is only
            // ~11 degrees vs 22.5 vertical, so width decides.
            // Generous pad so borders sit well inside.
            let aspect: Double
            if let bounds = scnView?.bounds, bounds.height > 0 {
                aspect = Double(bounds.width / bounds.height)
            } else {
                aspect = 0.46
            }
            let horizHalf = atan(tan(22.5 * Double.pi / 180) * aspect)
            let fitAngle = min(19 * Double.pi / 180, horizHalf * 0.88)
            let r = radius * 1.18 + 0.02
            let d = cos(r) + sin(r) / tan(fitAngle)
            let zoom = max(1.15, min(cruiseZoom, d))
            let result = (centre: centre, zoom: zoom)
            framingCache[country.name] = result
            return result
        }

        /// Advance autopilot one frame. Returns true if it owns
        /// the camera this frame.
        private func updateAutopilot(dt: TimeInterval) -> Bool {
            guard autopilotRunning else { return false }
            lastInteraction = Date()
            autopilotPhaseTime += dt
            let t = min(1, autopilotPhaseTime / autopilotPhaseDuration)
            switch autopilotPhase {
            case .travel:
                // Smoothstep ease in/out.
                let e = t * t * (3 - 2 * t)
                let dyaw = atan2(sin(legToYaw - legFromYaw),
                                 cos(legToYaw - legFromYaw))
                yaw = legFromYaw + dyaw * e
                pitch = legFromPitch + (legToPitch - legFromPitch) * e
                // Arc profile (Andy 2026-12-09, corrected): never
                // above the starting zoom. Rise back TO starting
                // height in the first 40% of the leg, cruise
                // there briefly, descend to framing zoom in the
                // last 40%. First leg from starting height simply
                // cruises then arcs down to the country. Rotation
                // is a direct flight to the next country — no
                // return to the starting position.
                func smooth(_ u: Double) -> Double {
                    let c = max(0, min(1, u))
                    return c * c * (3 - 2 * c)
                }
                if t < 0.4 {
                    camZ = legFromZoom
                        + (cruiseZoom - legFromZoom) * smooth(t / 0.4)
                } else if t < 0.6 {
                    camZ = cruiseZoom
                } else {
                    camZ = cruiseZoom
                        + (legToZoom - cruiseZoom)
                        * smooth((t - 0.6) / 0.4)
                }
                applyRotation()
                if t >= 1 {
                    yaw = legToYaw; pitch = legToPitch
                    camZ = legToZoom
                    applyRotation()
                    autopilotPhase = .dwell
                    autopilotPhaseTime = 0
                    autopilotPhaseDuration = 2.8
                }
            case .dwell:
                if t >= 1 { startAutopilotLeg() }
            }
            return true
        }

        /// Schedules at most one pending main-queue ripple update,
        /// and only while ripples are live — no per-frame allocation
        /// or queue traffic when the surface is quiet.
        private func scheduleRippleUpdateIfNeeded() {
            guard ripples.hasActiveRipples else { return }
            rippleScheduleLock.lock()
            if rippleUpdateScheduled {
                rippleScheduleLock.unlock()
                return
            }
            rippleUpdateScheduled = true
            rippleScheduleLock.unlock()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.rippleScheduleLock.lock()
                self.rippleUpdateScheduled = false
                self.rippleScheduleLock.unlock()
                self.ripples.update()
            }
        }

        // MARK: - Per-frame update

        /// Applies yaw/pitch as Rx(pitch) * Ry(yaw) — the gizmo's
        /// Three.js XYZ Euler composition. Composed explicitly rather
        /// than via eulerAngles so the order is unambiguous.
        private func applyRotation() {
            let qYaw = simd_quatf(angle: Float(yaw),
                                  axis: simd_float3(0, 1, 0))
            let qPitch = simd_quatf(angle: Float(pitch),
                                    axis: simd_float3(1, 0, 0))
            scene.globeNode.simdOrientation = qPitch * qYaw
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            let dt: TimeInterval
            if let last = lastFrameTime {
                dt = min(0.06, time - last)
            } else {
                dt = 1 / 60
            }
            lastFrameTime = time
            // Frame-normalised dt: 1.0 at 60 fps (gizmo loop dt).
            let dtF = dt * 60
            scene.updatePulse(time: time)
            // Ripple geometry is rebuilt every frame from lat/lon
            // anchors (gizmo behaviour), but only while ripples are
            // live. Hop to the main queue so it never races
            // gesture-driven spawns; coalesce so a busy main thread
            // never accumulates a backlog of stale ripple updates.
            scheduleRippleUpdateIfNeeded()

            // Ease the camera toward the pinch target distance
            // (gizmo: min(1, 0.25 * dt) per frame).
            let cameraZ = Double(scene.cameraNode.position.z)
            if abs(camZ - cameraZ) > 0.0001 {
                let zoomStep = min(1, 0.25 * dtF)
                scene.cameraNode.position.z =
                    Float(cameraZ + (camZ - cameraZ) * zoomStep)
            }
            // Keep the learn-window offset exact at the current
            // zoom (it depends on camera z).
            scene.applyLearnOffset()

            if isDragging { return }

            // Autopilot owns rotation/zoom while running.
            if updateAutopilot(dt: dt) { return }

            // Fly-to: shortest-path yaw wrap, 0.93 exponential ease.
            if let targetYaw = flyTargetYaw,
               let targetPitch = flyTargetPitch {
                lastInteraction = Date()
                let yawDiff = atan2(sin(targetYaw - yaw),
                                    cos(targetYaw - yaw))
                let pitchDiff = targetPitch - pitch
                let step = 1 - pow(0.93, dtF)
                yaw += yawDiff * step
                pitch += pitchDiff * step
                if abs(yawDiff) < 0.004 && abs(pitchDiff) < 0.004 {
                    yaw = targetYaw
                    pitch = targetPitch
                    cancelFlyTo()
                }
                applyRotation()
                return
            }

            // Gizmo loop order: inertia first (apply + decay), then
            // idle auto-rotate adds its yaw increment on top in the
            // same frame when the 5 s gate has passed.
            var rotated = false
            if abs(velYaw) > 0.00001 || abs(velPitch) > 0.00001 {
                yaw += velYaw * dtF
                pitch = max(-Coordinator.maxPitch,
                            min(Coordinator.maxPitch,
                                pitch + velPitch * dtF))
                let decay = pow(0.94, dtF)
                velYaw *= decay
                velPitch *= decay
                rotated = true
            } else {
                velYaw = 0
                velPitch = 0
            }

            // No idle drift while the quiz learn window is active:
            // the correct country must stay centred in the window
            // (it previously wandered off within seconds).
            if !scene.hasLearnOffset,
               Date().timeIntervalSince(lastInteraction)
                > Coordinator.idleAutoRotateDelay {
                yaw += Coordinator.idleSpinPerFrame * dtF
                rotated = true
            }

            if rotated {
                applyRotation()
            }
        }
    }
}


/// Command bridge from SwiftUI overlays into the globe coordinator.
/// The coordinator registers itself when the SCNView is made/updated;
/// overlay actions (mode switch, quiz answer, learn-window gestures)
/// call through here. All calls are main-thread UI actions.
final class GlobeBridge {
    weak var coordinator: GlobeView.Coordinator?

    func flyToCountry(_ country: Country, style: HighlightStyle) {
        coordinator?.flyToCountry(country, style: style)
    }

    func clearHighlight() {
        coordinator?.clearHighlight()
    }

    func setLearnFocusOffset(px: Double, py: Double,
                             viewWidth: Double, viewHeight: Double) {
        coordinator?.setLearnFocusOffset(px: px, py: py,
                                         viewWidth: viewWidth,
                                         viewHeight: viewHeight)
    }

    func clearLearnFocusOffset() {
        coordinator?.clearLearnFocusOffset()
    }

    func dragBy(dx: Double, dy: Double) {
        coordinator?.dragBy(dx: dx, dy: dy)
    }

    func zoomBy(ratio: Double) {
        coordinator?.zoomBy(ratio: ratio)
    }

    func beginAutopilot() {
        coordinator?.beginAutopilot()
    }

    func stopAutopilot() {
        coordinator?.stopAutopilot()
    }

    var autopilotRunning: Bool {
        coordinator?.autopilotRunning ?? false
    }
}

/// Single-pointer recogniser with gizmo pointer-event semantics:
/// reports touch-down immediately (`.began`), every move
/// (`.changed`), a second finger joining (`.multiTouch`, pinch
/// takes over), and lift-off (`.ended` / `.cancelled`).
///
/// This replaces a `UIPanGestureRecognizer`, which never begins
/// for a stationary tap — the touch goes `.possible -> .failed`
/// without ever delivering `.began`/`.ended` — so country-label
/// taps (and the pointer-down ripple) almost never fired. The
/// coordinator applies the gizmo tap rule itself: single pointer,
/// never multi-touch, Manhattan travel < 6 pt.
final class GlobePointerGestureRecognizer: UIGestureRecognizer {

    enum Phase {
        case began, changed, multiTouch, ended, cancelled
    }

    private(set) var phase: Phase = .began
    /// Tracked finger position in the recogniser's view.
    private(set) var currentLocation: CGPoint = .zero

    private var trackedTouch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>,
                               with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let view else { return }
        if trackedTouch == nil, let touch = touches.first {
            trackedTouch = touch
            currentLocation = touch.location(in: view)
            phase = .began
            state = .began
            // A second finger in the same event: multi-touch.
            if (event.allTouches?.count ?? 1) > 1 {
                phase = .multiTouch
                state = .changed
            }
        } else if trackedTouch != nil {
            // Second finger while tracking: pinch takes over.
            phase = .multiTouch
            state = .changed
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>,
                               with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let view, let trackedTouch,
              touches.contains(trackedTouch) else { return }
        currentLocation = trackedTouch.location(in: view)
        phase = .changed
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>,
                               with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let view else { return }
        if let trackedTouch, touches.contains(trackedTouch) {
            currentLocation = trackedTouch.location(in: view)
            phase = .ended
            state = .ended
        } else if trackedTouch != nil,
                  event.allTouches?.allSatisfy({
                      $0.phase == .ended || $0.phase == .cancelled
                  }) ?? false {
            // Defensive: never stay stuck in .began/.changed with a
            // stale tracked touch (that would swallow every later
            // touch as "second finger"). If everything is up, end.
            phase = .ended
            state = .ended
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>,
                                   with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        // Any cancellation ends the gesture — do not require the
        // tracked touch to be in the set, or a system cancellation
        // could leave the recogniser stuck mid-gesture forever.
        guard trackedTouch != nil else { return }
        phase = .cancelled
        state = .cancelled
    }

    override func reset() {
        super.reset()
        trackedTouch = nil
    }
}
