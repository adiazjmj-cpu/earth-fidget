import SceneKit
import UIKit
import QuartzCore

/// Surface ripples — expanding rings that bloom where a finger touches
/// the globe, on pointer-down and on each drag-rumble tick.
///
/// This reproduces the gizmo's implementation, with Andy's 2026-12-08
/// tuning: rings slightly smaller and more transparent than the gizmo
/// spec (max angular radius 0.13 vs 0.17 rad, ring opacities
/// [0.24, 0.19, 0.14] vs [0.35, 0.28, 0.20], glow 0.12 vs 0.18):
///
/// - Each ripple is stored as a **lat/lon anchor + spawn time** and is
///   parented inside the spinning globe (`rippleParent`), so it sticks
///   to the surface point that was touched while the globe rotates.
/// - Ring geometry is **rebuilt every frame**: 3 concentric rings of
///   64 segments whose vertices lie ON the sphere. Each vertex is the
///   spherical destination point at angular distance `angR` along a
///   great circle at one of 64 bearings (asin/atan2 formula), converted
///   back to 3D at radius `1.006 + k * 0.0015`. That keeps the ring
///   circular on the sphere even near the poles/antimeridian, instead
///   of a flat circle projected onto the ball.
/// - Lifetime 900 ms, expansion eased with easeOutCubic, max angular
///   radius 0.13 rad scaled per ring by `(1 + k * 0.15)`.
/// - Ring delays `[0, 0.12, 0.22]` of the lifetime (hidden until the
///   delay passes), colours `[white, #9fd8ff, #5eb3ff]`, starting
///   opacities `[0.24, 0.19, 0.14]` fading quadratically `(1 - p)^2`.
/// - A soft radial-gradient glow (white centre → transparent #9fd8ff
///   edge) sits at radius 1.007, oriented along the surface normal,
///   scales with the ripple, and fades 0.12 → 0.
/// - At most 12 ripples; spawning a 13th removes the oldest.
final class RippleManager {

    private static let maxRipples = 12
    private static let lifetime: TimeInterval = 0.9
    private static let segments = 64
    private static let maxAngularRadius = 0.13 // radians (~7.4 degrees); gizmo spec 0.17, Andy 2026-12-08 smaller
    private static let ringDelays: [Double] = [0, 0.12, 0.22] // fraction of lifetime
    private static let ringColors: [UIColor] = [
        .white,
        UIColor(red: 0x9F / 255.0, green: 0xD8 / 255.0, blue: 1.0, alpha: 1.0), // #9fd8ff
        UIColor(red: 0x5E / 255.0, green: 0xB3 / 255.0, blue: 1.0, alpha: 1.0)  // #5eb3ff
    ]
    private static let ringStartOpacities: [CGFloat] = [0.24, 0.19, 0.14] // gizmo spec [0.35, 0.28, 0.20], Andy 2026-12-08 more transparent

    private weak var parent: SCNNode?
    private var ripples: [Ripple] = []
    private let glowTexture = RippleManager.glowSpriteTexture()

    private final class Ripple {
        let latitude: Double
        let longitude: Double
        let startTime: TimeInterval
        let container = SCNNode()
        var ringNodes: [SCNNode] = []
        var ringMaterials: [SCNMaterial] = []
        var glowNode: SCNNode?

        init(latitude: Double, longitude: Double, startTime: TimeInterval) {
            self.latitude = latitude
            self.longitude = longitude
            self.startTime = startTime
        }
    }

    init(parent: SCNNode) {
        self.parent = parent
    }

    /// Lets the render loop skip all ripple work when none are live.
    var hasActiveRipples: Bool { !ripples.isEmpty }

    // MARK: - Spawning

    /// Spawn a ripple anchored at a geographic point on the surface.
    func spawn(latitude: Double, longitude: Double) {
        guard let parent = parent else { return }

        while ripples.count >= RippleManager.maxRipples {
            let oldest = ripples.removeFirst()
            oldest.container.removeFromParentNode()
        }

        let ripple = Ripple(latitude: latitude,
                            longitude: longitude,
                            startTime: CACurrentMediaTime())
        ripple.container.renderingOrder = 10
        parent.addChildNode(ripple.container)

        for k in 0..<3 {
            let material = SCNMaterial()
            material.diffuse.contents = RippleManager.ringColors[k]
            material.lightingModel = .constant
            material.blendMode = .add
            material.isDoubleSided = true
            material.writesToDepthBuffer = false
            let node = SCNNode()
            node.opacity = 0
            node.isHidden = true
            node.renderingOrder = 10 + k
            ripple.container.addChildNode(node)
            ripple.ringNodes.append(node)
            ripple.ringMaterials.append(material)
        }

        let glow = makeGlow(latitude: latitude, longitude: longitude)
        ripple.container.addChildNode(glow)
        ripple.glowNode = glow

        ripples.append(ripple)
        updateRipple(ripple, now: ripple.startTime)
    }

    /// Convenience for call sites that have a globe-local 3D point.
    func spawn(at point: SCNVector3) {
        let coordinate = latLon(from: point)
        spawn(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    /// Removes every live ripple immediately (e.g. on mode switch).
    func clearAll() {
        for ripple in ripples { ripple.container.removeFromParentNode() }
        ripples.removeAll()
    }

    // MARK: - Per-frame update

    /// Rebuilds every live ripple's geometry for the current moment.
    /// Called every frame from the render loop (via the main queue).
    func update() {
        guard !ripples.isEmpty else { return }
        let now = CACurrentMediaTime()
        ripples.removeAll { ripple in
            if now - ripple.startTime >= RippleManager.lifetime {
                ripple.container.removeFromParentNode()
                return true
            }
            updateRipple(ripple, now: now)
            return false
        }
    }

    private func updateRipple(_ ripple: Ripple, now: TimeInterval) {
        let age = (now - ripple.startTime) / RippleManager.lifetime // 0...1

        for k in 0..<3 {
            let delay = RippleManager.ringDelays[k]
            let node = ripple.ringNodes[k]
            guard age > delay else {
                node.isHidden = true
                continue
            }
            // This ring's own progress, 0...1 across its visible life.
            let p = min(1, (age - delay) / (1 - delay))
            let eased = 1 - pow(1 - p, 3) // easeOutCubic
            let angularRadius = RippleManager.maxAngularRadius
                * (1 + Double(k) * 0.15) * eased
            let radius = 1.006 + Double(k) * 0.0015

            node.geometry = ringGeometry(latitude: ripple.latitude,
                                         longitude: ripple.longitude,
                                         angularRadius: angularRadius,
                                         radius: radius,
                                         material: ripple.ringMaterials[k])
            node.opacity = RippleManager.ringStartOpacities[k]
                * CGFloat((1 - p) * (1 - p))
            node.isHidden = false
        }

        // Glow scales with the ripple and fades 0.12 -> 0 (gizmo 0.18).
        if let glow = ripple.glowNode {
            let p = min(1, age)
            let eased = 1 - pow(1 - p, 3)
            let angularRadius = RippleManager.maxAngularRadius * eased
            // Gizmo: glow circle scaled by angR * 0.6 (a radius), so
            // its diameter is 1.2 * angR — a soft centre bloom clearly
            // smaller than the rings.
            let diameter = max(0.001, CGFloat(angularRadius * 1.2))
            glow.scale = SCNVector3(diameter, diameter, 1)
            glow.opacity = 0.12 * CGFloat((1 - p) * (1 - p))
        }
    }

    /// One ring as line-segment geometry whose 64 vertices lie on the
    /// sphere at the given radius, each at angular distance
    /// `angularRadius` from the anchor along a great circle.
    private func ringGeometry(latitude: Double,
                              longitude: Double,
                              angularRadius: Double,
                              radius: Double,
                              material: SCNMaterial) -> SCNGeometry {
        var vertices: [SCNVector3] = []
        vertices.reserveCapacity(RippleManager.segments)
        for i in 0..<RippleManager.segments {
            let bearing = Double(i) / Double(RippleManager.segments) * 2 * .pi
            let destination = destinationPoint(latitude: latitude,
                                               longitude: longitude,
                                               bearing: bearing,
                                               angularDistance: angularRadius)
            vertices.append(vector3(latitude: destination.latitude,
                                    longitude: destination.longitude,
                                    radius: radius))
        }
        var indices: [Int32] = []
        indices.reserveCapacity(RippleManager.segments * 2)
        for i in 0..<RippleManager.segments {
            indices.append(Int32(i))
            indices.append(Int32((i + 1) % RippleManager.segments))
        }
        let source = SCNGeometrySource(vertices: vertices)
        let element = SCNGeometryElement(indices: indices, primitiveType: .line)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        geometry.firstMaterial = material
        // No frustum-culling workaround needed: unlike the gizmo's
        // pre-allocated buffer, this geometry's bounds are computed
        // from the actual ring vertices, so it is never culled while
        // any part of the ring is on screen.
        return geometry
    }

    /// Spherical destination point: starting at (lat, lon), travel
    /// `angularDistance` radians along the great circle at `bearing`.
    /// The asin/atan2 formula the gizmo uses, so rings stay circular
    /// on the sphere near poles and the antimeridian.
    private func destinationPoint(latitude: Double,
                                  longitude: Double,
                                  bearing: Double,
                                  angularDistance: Double) -> GeoCoordinate {
        let phi1 = latitude * .pi / 180
        let lambda1 = longitude * .pi / 180
        let sinPhi2 = sin(phi1) * cos(angularDistance)
            + cos(phi1) * sin(angularDistance) * cos(bearing)
        let phi2 = asin(max(-1, min(1, sinPhi2)))
        let lambda2 = lambda1 + atan2(
            sin(bearing) * sin(angularDistance) * cos(phi1),
            cos(angularDistance) - sin(phi1) * sin(phi2)
        )
        return GeoCoordinate(latitude: phi2 * 180 / .pi,
                             longitude: lambda2 * 180 / .pi)
    }

    // MARK: - Glow

    private func makeGlow(latitude: Double, longitude: Double) -> SCNNode {
        let plane = SCNPlane(width: 1, height: 1)
        let material = SCNMaterial()
        material.diffuse.contents = glowTexture
        material.lightingModel = .constant
        material.blendMode = .add
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        plane.firstMaterial = material
        let node = SCNNode(geometry: plane)
        node.renderingOrder = 9
        node.opacity = 0.12
        node.scale = SCNVector3(0.001, 0.001, 1)

        // Flat on the surface at radius 1.007, facing along the
        // surface normal (gizmo: lookAt along the normal — NOT
        // billboarded to the camera).
        let center = vector3(latitude: latitude, longitude: longitude, radius: 1.007)
        node.position = center
        let outward = SCNVector3(center.x * 2, center.y * 2, center.z * 2)
        // Up reference: local north, unless the anchor is near a pole.
        let up: SCNVector3 = abs(latitude) > 80
            ? SCNVector3(1, 0, 0)
            : SCNVector3(0, 1, 0)
        node.look(at: outward, up: up, localFront: SCNVector3(0, 0, 1))
        return node
    }

    /// Radial-gradient sprite: white centre fading to a transparent
    /// #9fd8ff edge (the gizmo's 128x128 canvas texture).
    private static func glowSpriteTexture() -> UIImage {
        let size = CGSize(width: 128, height: 128)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            let ctx = context.cgContext
            let edge = UIColor(red: 0x9F / 255.0, green: 0xD8 / 255.0,
                               blue: 1.0, alpha: 0.0)
            let colors = [
                UIColor(white: 1.0, alpha: 1.0).cgColor,
                UIColor(red: 0x9F / 255.0, green: 0xD8 / 255.0,
                        blue: 1.0, alpha: 0.45).cgColor,
                edge.cgColor
            ] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: colors,
                                      locations: [0.0, 0.4, 1.0])!
            ctx.drawRadialGradient(gradient,
                                   startCenter: CGPoint(x: 64, y: 64), startRadius: 0,
                                   endCenter: CGPoint(x: 64, y: 64), endRadius: 64,
                                   options: [])
        }
    }
}
