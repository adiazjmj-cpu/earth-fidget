import SceneKit
import UIKit
import CoreImage

/// Which highlight construction to build (gizmo `setHighlight`
/// branches on mode at build time).
enum HighlightStyle {
    case explore
    case quiz
    /// Autopilot: same bright yellow, thinner so the line
    /// cannot eat a small country at framing zoom (Andy
    /// 2026-12-09). Border detail unchanged.
    case autopilot
}

/// Builds and owns the SceneKit scene for the globe.
///
/// Structure (all radii relative to the radius-1 Earth):
///
/// ```
/// scene.rootNode
/// ├── atmosphereNode     (r=1.08 back-face halo — scene-level, NOT in the
/// │                       globe, so it stays centred while the planet spins)
/// ├── cameraNode         (perspective camera, z = 1.15...6.0)
/// ├── globeNode          (everything that spins with the Earth)
/// │   ├── earthNode      (SCNSphere r=1, Blue Marble texture)
/// │   ├── bordersNode    (one merged line geometry, r=1.002)
/// │   ├── highlightNode  (yellow selection outline, rebuilt on tap)
/// │   ├── rippleGroup    (surface ripples — see RippleManager)
/// │   ├── starNodes      (tiny pinpoint stars on a shell r=18...40,
/// │   │                   INSIDE the globe so they rotate WITH it,
/// │   │                   exactly like Andy's gizmo)
/// │   └── milkyWayNode   (Andy real 8K Milky Way sky sphere —
/// │                       Andy's real 8K image, rotating with globe)
/// └── lights
/// ```
///
/// The texture is the NASA Blue Marble Next Generation July 2004 base map
/// (`earth-texture-4096x2048.png`, public domain, credit
/// "NASA Earth Observatory"). It is equirectangular, 2:1, and exactly
/// periodic at the seam, so it maps cleanly onto `SCNSphere`.
final class GlobeScene {

    // MARK: - Radii (the contract — keep these in sync with BorderData)

    /// Earth radius. Everything else is relative to this.
    static let earthRadius: CGFloat = 1.0
    /// Country border lines sit just above the surface.
    static let borderRadius: CGFloat = 1.002
    /// Selection core outline.
    static let highlightRadius: CGFloat = 1.004
    /// Selection glow copy.
    static let highlightGlowRadius: CGFloat = 1.008

    // MARK: - Nodes

    let scene = SCNScene()
    let globeNode = SCNNode()
    let atmosphereNode = SCNNode()
    let cameraNode = SCNNode()
    private let highlightNode = SCNNode()
    private let rippleGroup = SCNNode()

    private var highlightCoreMaterial: SCNMaterial?
    private var highlightGlowMaterial: SCNMaterial?
    private var highlightStyle: HighlightStyle = .explore
    /// Learn-window camera offset in screen points (window centre
    /// minus viewport centre), reapplied every frame so pinch zoom
    /// keeps the country centred in the window.
    private var learnOffset: (px: Double, py: Double,
                              viewWidth: Double, viewHeight: Double)?
    /// Sky (Milky Way) material, kept so the texture can be swapped
    /// live between the 4096 runtime copy and the full 8K original
    /// from Settings without touching rotation/selection/camera.
    private var skyMaterial: SCNMaterial?
    /// Which sky texture is currently applied (or loading).
    private(set) var full8kSkyEnabled = false
    /// Monotonic token so a slow 8K load cannot overwrite a newer
    /// toggle back to 4096 (and vice versa).
    private var skyLoadToken = 0

    /// Set by the view each frame; drives the highlight pulse.
    var time: TimeInterval = 0

    // MARK: - Build

    init(borderData: BorderData, full8kSky: Bool = false) {
        scene.background.contents = UIColor.black
        buildCamera()
        buildLights()
        buildGlobe(borderData: borderData)
        buildStars()
        buildMilkyWay(full8k: full8kSky)
        scene.rootNode.addChildNode(globeNode)
        buildAtmosphere()
    }

    // MARK: - Earth + borders

    private func buildGlobe(borderData: BorderData) {
        // --- The ball: radius-1 sphere, Blue Marble texture. ---
        let sphere = SCNSphere(radius: GlobeScene.earthRadius)
        sphere.segmentCount = 192
        let earthMaterial = SCNMaterial()
        earthMaterial.diffuse.contents = UIImage(named: "earth-texture-4096x2048")
        earthMaterial.diffuse.mipFilter = .linear
        earthMaterial.diffuse.minificationFilter = .linear
        earthMaterial.diffuse.magnificationFilter = .linear
        // Unlit, like the gizmo: the texture (Blue Marble topography +
        // bathymetry, shadow-lifted for vibrant ocean detail) shows at
        // full vibrancy instead of being shaded down by scene lights.
        earthMaterial.lightingModel = .constant
        earthMaterial.roughness.contents = 0.9
        earthMaterial.metalness.contents = 0.0
        sphere.firstMaterial = earthMaterial
        let earthNode = SCNNode(geometry: sphere)
        earthNode.name = "earth"
        globeNode.addChildNode(earthNode)

        // --- Borders: one merged line geometry for all 258 features. ---
        // Lines are drawn as 3D geometry at r=1.002, NOT baked into the
        // texture, so they never stretch near the poles.
        let segments = borderData.borderSegments(radius: Double(GlobeScene.borderRadius))
        let bordersGeometry = lineGeometry(segments: segments)
        let borderMaterial = SCNMaterial()
        borderMaterial.diffuse.contents = UIColor(red: 0.82, green: 0.91, blue: 1.0, alpha: 0.9)
        borderMaterial.lightingModel = .constant
        borderMaterial.isDoubleSided = true
        bordersGeometry.firstMaterial = borderMaterial
        let bordersNode = SCNNode(geometry: bordersGeometry)
        bordersNode.name = "borders"
        globeNode.addChildNode(bordersNode)

        globeNode.addChildNode(highlightNode)
        globeNode.addChildNode(rippleGroup)
    }

    /// Builds an `SCNGeometry` of 1-px line segments from endpoint pairs.
    /// (SceneKit line width is fixed at 1 px on iOS; the gizmo's "wider
    /// glow" is likewise just a second line at a larger radius with lower
    /// opacity and additive blending — see `setHighlight`.)
    func lineGeometry(segments: [(SCNVector3, SCNVector3)]) -> SCNGeometry {
        var vertices: [SCNVector3] = []
        vertices.reserveCapacity(segments.count * 2)
        // SCNGeometryElement's convenience initialiser takes [Int32].
        var indices: [Int32] = []
        indices.reserveCapacity(segments.count * 2)
        for (index, segment) in segments.enumerated() {
            vertices.append(segment.0)
            vertices.append(segment.1)
            indices.append(Int32(index * 2))
            indices.append(Int32(index * 2 + 1))
        }
        let source = SCNGeometrySource(vertices: vertices)
        let element = SCNGeometryElement(indices: indices, primitiveType: .line)
        return SCNGeometry(sources: [source], elements: [element])
    }

    /// Builds a flat ribbon (triangle strip quads) along border
    /// segments, lying on the sphere surface. SceneKit lines are
    /// fixed at 1px, which made the selection highlight nearly
    /// invisible; the gizmo highlight reads ~2px with a soft halo.
    /// Core ribbon half-width 0.0035 (~1.6pt at opening zoom),
    /// glow ribbon 0.0075 (~3.4pt halo). Colours/pulse unchanged.
    func ribbonGeometry(segments: [(SCNVector3, SCNVector3)],
                        halfWidth: Float) -> SCNGeometry {
        var vertices: [SCNVector3] = []
        vertices.reserveCapacity(segments.count * 4)
        var indices: [Int32] = []
        indices.reserveCapacity(segments.count * 6)
        for (a, b) in segments {
            let tx = b.x - a.x, ty = b.y - a.y, tz = b.z - a.z
            let tLen = sqrt(tx * tx + ty * ty + tz * tz)
            guard tLen > 1e-7 else { continue }
            // Radial direction at the segment midpoint.
            var rx = a.x + b.x, ry = a.y + b.y, rz = a.z + b.z
            let rLen = sqrt(rx * rx + ry * ry + rz * rz)
            guard rLen > 1e-7 else { continue }
            rx /= rLen; ry /= rLen; rz /= rLen
            // Side = radial x tangent, scaled to half-width.
            let ux = tx / tLen, uy = ty / tLen, uz = tz / tLen
            let sx = (ry * uz - rz * uy) * halfWidth
            let sy = (rz * ux - rx * uz) * halfWidth
            let sz = (rx * uy - ry * ux) * halfWidth
            let base = Int32(vertices.count)
            vertices.append(SCNVector3(a.x + sx, a.y + sy, a.z + sz))
            vertices.append(SCNVector3(a.x - sx, a.y - sy, a.z - sz))
            vertices.append(SCNVector3(b.x + sx, b.y + sy, b.z + sz))
            vertices.append(SCNVector3(b.x - sx, b.y - sy, b.z - sz))
            indices.append(contentsOf: [base, base + 1, base + 2,
                                        base + 1, base + 3, base + 2])
        }
        let source = SCNGeometrySource(vertices: vertices)
        let element = SCNGeometryElement(indices: indices,
                                         primitiveType: .triangles)
        return SCNGeometry(sources: [source], elements: [element])
    }

    /// One continuous ribbon per border ring with mitered joins
    /// (Andy 2026-12-09: highlight looked spiky). The old build
    /// was thousands of independent per-segment quads (plus a
    /// wider glow clone); quads overlapped/gapped at corners,
    /// worst at close zoom. Here vertices are shared between
    /// segments and each join's side direction is the average of
    /// the two segment sides, lengthened by 1/cos(half-angle),
    /// capped at 2.5x so acute corners bevel instead of spiking.
    /// The centreline passes through the exact border vertices:
    /// smoothing the joins costs no precision.
    func smoothRibbonGeometry(rings: [[SCNVector3]],
                              halfWidth: Float,
                              adaptiveThin: Bool = false) -> SCNGeometry {
        var vertices: [SCNVector3] = []
        var indices: [Int32] = []

        func sideDirection(from a: SCNVector3,
                           to b: SCNVector3) -> (Float, Float, Float)? {
            let tx = b.x - a.x, ty = b.y - a.y, tz = b.z - a.z
            let tLen = sqrt(tx * tx + ty * ty + tz * tz)
            guard tLen > 1e-7 else { return nil }
            var rx = a.x + b.x, ry = a.y + b.y, rz = a.z + b.z
            let rLen = sqrt(rx * rx + ry * ry + rz * rz)
            guard rLen > 1e-7 else { return nil }
            rx /= rLen; ry /= rLen; rz /= rLen
            let ux = tx / tLen, uy = ty / tLen, uz = tz / tLen
            return (ry * uz - rz * uy,
                    rz * ux - rx * uz,
                    rx * uy - ry * ux)
        }

        for rawRing in rings where rawRing.count > 1 {
            // Subdivide long segments along the great circle
            // (slerp): added points lie on the true border path
            // over the sphere, so faceting/jagged chords smooth
            // out with zero detail removed (Andy 2026-12-09).
            var ring: [SCNVector3] = []
            for i in rawRing.indices {
                let a = rawRing[i]
                ring.append(a)
                let b = rawRing[(i + 1) % rawRing.count]
                let chord = sqrt(pow(b.x - a.x, 2)
                                 + pow(b.y - a.y, 2)
                                 + pow(b.z - a.z, 2))
                let steps = Int(chord / 0.008)
                if steps > 1, chord < 0.5 {
                    let radius = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
                    for s in 1..<steps {
                        let t = Float(s) / Float(steps)
                        var px = a.x + (b.x - a.x) * t
                        var py = a.y + (b.y - a.y) * t
                        var pz = a.z + (b.z - a.z) * t
                        let len = sqrt(px * px + py * py + pz * pz)
                        guard len > 1e-7 else { continue }
                        px *= radius / len; py *= radius / len
                        pz *= radius / len
                        ring.append(SCNVector3(px, py, pz))
                    }
                }
            }
            let n = ring.count
            // Adaptive thickness (autopilot, Andy 2026-12-09):
            // scale each ring's width to that ring's own size so
            // small islands (Falkland, Faroe, Fiji, Philippines,
            // South Georgia) keep their detail instead of being
            // swallowed by a mainland-width line.
            var ringHalfWidth = halfWidth
            if adaptiveThin {
                var cx: Float = 0, cy: Float = 0, cz: Float = 0
                for p in ring { cx += p.x; cy += p.y; cz += p.z }
                cx /= Float(n); cy /= Float(n); cz /= Float(n)
                var ringRadius: Float = 0
                for p in ring {
                    let d = sqrt(pow(p.x - cx, 2) + pow(p.y - cy, 2)
                                 + pow(p.z - cz, 2))
                    ringRadius = max(ringRadius, d)
                }
                ringHalfWidth = min(halfWidth,
                                    max(0.00045, ringRadius * 0.06))
            }
            // Closed unless this is an antimeridian-split piece
            // whose ends are far apart.
            let endGap = sqrt(pow(ring[0].x - ring[n - 1].x, 2)
                              + pow(ring[0].y - ring[n - 1].y, 2)
                              + pow(ring[0].z - ring[n - 1].z, 2))
            let closed = n > 2 && endGap < 0.2
            // Side direction per segment (last wraps if closed).
            let segCount = closed ? n : n - 1
            var sides: [(Float, Float, Float)] = []
            sides.reserveCapacity(segCount)
            for i in 0..<segCount {
                let a = ring[i], b = ring[(i + 1) % n]
                sides.append(sideDirection(from: a, to: b)
                             ?? (0, 0, 0))
            }
            let base = Int32(vertices.count)
            for i in 0..<n {
                let p = ring[i]
                let prev = sides[(i - 1 + segCount) % segCount]
                let next = sides[i % segCount]
                // Miter: average side, scaled 1/cos(half-angle).
                var mx = prev.0 + next.0
                var my = prev.1 + next.1
                var mz = prev.2 + next.2
                let mLen = sqrt(mx * mx + my * my + mz * mz)
                if mLen < 1e-6 {
                    // 180-degree turn: fall back to next side.
                    mx = next.0; my = next.1; mz = next.2
                } else {
                    mx /= mLen; my /= mLen; mz /= mLen
                }
                let cosHalf = max(0.4,
                    mx * next.0 + my * next.1 + mz * next.2)
                let w = ringHalfWidth / cosHalf
                vertices.append(SCNVector3(p.x + mx * w,
                                           p.y + my * w,
                                           p.z + mz * w))
                vertices.append(SCNVector3(p.x - mx * w,
                                           p.y - my * w,
                                           p.z - mz * w))
            }
            for i in 0..<segCount {
                let a = base + Int32(i * 2)
                let b = base + Int32(((i + 1) % n) * 2)
                indices.append(contentsOf: [a, a + 1, b,
                                            a + 1, b + 1, b])
            }
        }
        let source = SCNGeometrySource(vertices: vertices)
        let element = SCNGeometryElement(indices: indices,
                                         primitiveType: .triangles)
        return SCNGeometry(sources: [source], elements: [element])
    }

    // MARK: - Selection highlight

    /// Highlight a country, gizmo `setHighlight(rec)`:
    /// - Explore: core #ffe66d at r=1.004 + glow copy #ffcc33 at
    ///   r=1.008 additive, both pulsing together.
    /// - Quiz: static pale core #fff6c0 at r=1.004, opacity 0.95,
    ///   plus a true light-emanation learn glow — the country filled
    ///   on a 1024x512 equirect canvas, blurred twice at 18px,
    ///   draped on an r=1.03 sphere, amber #ffb840 additive,
    ///   breathing. Light bleeds beyond the country's shape.
    ///
    /// Additive materials ignore `transparency` in SceneKit
    /// (measured for the atmosphere), so additive pulse/breathing
    /// is done by scaling the diffuse RGB, not transparency.
    func setHighlight(country: Country, borderData: BorderData,
                      style: HighlightStyle = .explore) {
        clearHighlight()
        highlightStyle = style

        switch style {
        case .explore, .autopilot:
            // One thick bright-yellow smooth ribbon (Andy
            // 2026-12-09) — no glow clone, mitered joins.
            let coreMaterial = SCNMaterial()
            coreMaterial.diffuse.contents = UIColor(
                red: 1.0, green: 0xe6 / 255, blue: 0x00 / 255, alpha: 1.0)
            coreMaterial.lightingModel = .constant
            coreMaterial.isDoubleSided = true
            coreMaterial.transparency = 0.95
            coreMaterial.writesToDepthBuffer = false
            let coreGeometry = smoothRibbonGeometry(
                rings: borderData.rings(
                    for: country,
                    radius: Double(GlobeScene.highlightRadius)),
                halfWidth: style == .autopilot ? 0.0020 : 0.005,
                adaptiveThin: style == .autopilot)
            coreGeometry.firstMaterial = coreMaterial
            let coreNode = SCNNode(geometry: coreGeometry)
            coreNode.renderingOrder = 3
            highlightNode.addChildNode(coreNode)
            highlightCoreMaterial = coreMaterial
            highlightGlowMaterial = nil

        case .quiz:
            let coreMaterial = SCNMaterial()
            coreMaterial.diffuse.contents = UIColor(
                red: 1.0, green: 0xf6 / 255, blue: 0xc0 / 255, alpha: 1.0)
            coreMaterial.lightingModel = .constant
            coreMaterial.isDoubleSided = true
            coreMaterial.transparency = 0.95
            coreMaterial.writesToDepthBuffer = false
            let coreGeometry = smoothRibbonGeometry(
                rings: borderData.rings(
                    for: country,
                    radius: Double(GlobeScene.highlightRadius)),
                halfWidth: 0.005)
            coreGeometry.firstMaterial = coreMaterial
            let coreNode = SCNNode(geometry: coreGeometry)
            coreNode.renderingOrder = 3
            highlightNode.addChildNode(coreNode)
            highlightCoreMaterial = coreMaterial

            if let glowImage = GlobeScene.learnGlowTexture(country: country) {
                let sphere = SCNSphere(radius: 1.03)
                sphere.segmentCount = 96
                let glowMaterial = SCNMaterial()
                glowMaterial.diffuse.contents = glowImage
                glowMaterial.diffuse.mipFilter = .linear
                glowMaterial.diffuse.minificationFilter = .linear
                glowMaterial.diffuse.magnificationFilter = .linear
                // Amber #ffb840, scaled by the breathing factor in
                // updatePulse (additive ignores transparency).
                glowMaterial.multiply.contents = GlobeScene.scaledColor(
                    red: 1.0, green: 0xb8 / 255, blue: 0x40 / 255,
                    factor: 0.85)
                glowMaterial.lightingModel = .constant
                glowMaterial.blendMode = .add
                glowMaterial.writesToDepthBuffer = false
                sphere.firstMaterial = glowMaterial
                let glowNode = SCNNode(geometry: sphere)
                glowNode.renderingOrder = 2
                highlightNode.addChildNode(glowNode)
                highlightGlowMaterial = glowMaterial
            }
        }
    }

    /// Clears the selection highlight (popup close, mode switch, new
    /// question). Disposes the old geometries, like the gizmo's
    /// `clearHighlight`.
    func clearHighlight() {
        for child in highlightNode.childNodes {
            child.geometry = nil
            child.removeFromParentNode()
        }
        highlightCoreMaterial = nil
        highlightGlowMaterial = nil
    }

    /// Called every frame: drives the highlight pulse/breathing.
    /// Gizmo loop formulas (t in ms there, seconds here):
    /// explore core 0.75+0.25|sin(t*0.005)|, glow 0.25+0.2|sin|;
    /// quiz glow 0.65+0.25 sin(t*0.0035), core static.
    func updatePulse(time: TimeInterval) {
        applyLearnOffset()
        switch highlightStyle {
        case .explore, .autopilot:
            guard highlightCoreMaterial != nil else { return }
            let s = abs(sin(time * 5.0))
            highlightCoreMaterial?.transparency = CGFloat(0.75 + 0.25 * s)
            highlightGlowMaterial?.diffuse.contents = GlobeScene.scaledColor(
                red: 1.0, green: 0xcc / 255, blue: 0x33 / 255,
                factor: CGFloat(0.25 + 0.20 * s))
        case .quiz:
            guard let glow = highlightGlowMaterial else { return }
            let factor = CGFloat(0.65 + 0.25 * sin(time * 3.5))
            glow.multiply.contents = GlobeScene.scaledColor(
                red: 1.0, green: 0xb8 / 255, blue: 0x40 / 255,
                factor: factor)
        }
    }

    static func scaledColor(red: CGFloat, green: CGFloat, blue: CGFloat,
                            factor: CGFloat) -> UIColor {
        UIColor(red: red * factor, green: green * factor,
                blue: blue * factor, alpha: 1.0)
    }

    /// Country fill on a 1024x512 equirectangular canvas, blurred
    /// twice at 18px — the gizmo learn-glow texture. Rings are
    /// unwrapped in longitude and drawn at -360/0/+360 offsets, so
    /// antimeridian countries (Russia, Fiji) never streak.
    /// Generated only when a quiz answer lands.
    static func learnGlowTexture(country: Country) -> UIImage? {
        let width = 1024.0, height = 512.0
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: width, height: height))
        let filled = renderer.image { context in
            let ctx = context.cgContext
            ctx.setFillColor(UIColor.white.cgColor)
            for polygon in country.polygons {
                for offset in [-width, 0, width] {
                    let path = CGMutablePath()
                    for ring in polygon {
                        guard ring.count >= 3 else { continue }
                        // Unwrap longitudes so the ring is contiguous.
                        var points: [(lon: Double, lat: Double)] = [
                            (ring[0].longitude, ring[0].latitude)]
                        for point in ring.dropFirst() {
                            var lon = point.longitude
                            let previous = points[points.count - 1].lon
                            while lon - previous > 180 { lon -= 360 }
                            while lon - previous < -180 { lon += 360 }
                            points.append((lon, point.latitude))
                        }
                        for (index, point) in points.enumerated() {
                            let x = (point.lon + 180) / 360 * width + offset
                            let y = (90 - point.lat) / 180 * height
                            if index == 0 {
                                path.move(to: CGPoint(x: x, y: y))
                            } else {
                                path.addLine(to: CGPoint(x: x, y: y))
                            }
                        }
                        path.closeSubpath()
                    }
                    ctx.addPath(path)
                    ctx.fillPath(using: .evenOdd)
                }
            }
        }
        guard var ciImage = CIImage(image: filled) else { return filled }
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        for _ in 0..<2 {
            guard let blur = CIFilter(name: "CIGaussianBlur") else { break }
            blur.setValue(ciImage, forKey: kCIInputImageKey)
            blur.setValue(18.0, forKey: kCIInputRadiusKey)
            guard let output = blur.outputImage else { break }
            ciImage = output.cropped(
                to: CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard let cgImage = ciContext.createCGImage(
            ciImage, from: CGRect(x: 0, y: 0, width: width, height: height))
        else { return filled }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - Learn-window camera offset

    /// Gizmo `camera.setViewOffset`: shift the projection so the
    /// country centres in the learn window, not the screen.
    /// SceneKit has no view offset, so the camera node is shifted
    /// laterally by the equivalent amount at the globe's distance;
    /// the whole scene (globe + atmosphere) shifts together, as
    /// with setViewOffset. px/py are window centre minus viewport
    /// centre in screen points.
    func setLearnFocusOffset(px: Double, py: Double,
                             viewWidth: Double, viewHeight: Double) {
        learnOffset = (px, py, viewWidth, viewHeight)
        applyLearnOffset()
    }

    func clearLearnFocusOffset() {
        learnOffset = nil
        cameraNode.position.x = 0
        cameraNode.position.y = 0
    }

    /// True while the quiz learn window is active; idle
    /// auto-rotate is suppressed then so the centred country
    /// does not drift out of the window.
    var hasLearnOffset: Bool { learnOffset != nil }

    /// Reapplied per frame by the renderer so pinch zoom keeps
    /// the country centred in the learn window.
    func applyLearnOffset() {
        guard let offset = learnOffset,
              offset.viewWidth > 0, offset.viewHeight > 0 else { return }
        // Lateral camera shift that moves the globe-centre point
        // (front of sphere, z = +1) by exactly px/py screen
        // points. The point is (z - 1) from the camera, NOT z:
        // using z overshot the offset by z/(z-1) (~29% at the
        // 4.5 start zoom), so the country landed past the window
        // centre. focal = (viewHeight/2) / tan(fov/2), fov 45.
        let z = Double(cameraNode.position.z)
        let focal = (offset.viewHeight / 2)
            / tan(22.5 * Double.pi / 180)
        let depth = max(0.05, z - 1)
        cameraNode.position.x = Float(-offset.px * depth / focal)
        cameraNode.position.y = Float(offset.py * depth / focal)
    }

    // MARK: - Ripples

    /// The node ripples attach to (inside the globe, so they stick to the
    /// surface as it spins).
    var rippleParent: SCNNode { rippleGroup }

    // MARK: - Camera + lights

    private func buildCamera() {
        let camera = SCNCamera()
        camera.fieldOfView = 45
        camera.zNear = 0.1
        camera.zFar = 200
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, 5.1) // banner mode start (Andy 2026-12-08)
        scene.rootNode.addChildNode(cameraNode)
    }

    private func buildLights() {
        // Strong ambient so the photo stays bright and readable, plus a
        // gentle directional "sun" for a hint of depth.
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 900
        ambient.light?.color = UIColor(white: 1.0, alpha: 1.0)
        scene.rootNode.addChildNode(ambient)

        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 500
        sun.position = SCNVector3(2, 1, 3)
        sun.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(sun)
    }

    // MARK: - Atmosphere (exact gizmo rim)

    /// The glowing rim, exactly as in Andy's gizmo
    /// (globe-atmosphere-spec-2026-12-08.md): one extra sphere 8% larger
    /// than the planet, back faces only, flat unlit #3a7bff at 12%
    /// opacity, additive blending, no depth writes. Not a shader, not
    /// Fresnel, no blur — the softness is the low opacity added against
    /// black space. Added to the SCENE root, not the globe, so it stays
    /// centred and symmetrical while the planet spins underneath.
    ///
    /// SceneKit quirk (measured offscreen, 2026-12-08): with
    /// `blendMode = .add`, `material.transparency` is ignored entirely
    /// — transparency 0.12 rendered pixel-identical to solid — and
    /// diffuse alpha overshoots because the add happens in linear
    /// space (alpha 0.12 → RGB 18,59,116 over black). So the 12%
    /// opacity is baked in by premultiplying the RGB instead, with a
    /// calibrated factor of 0.10, which measured RGB(5,14,33) over
    /// black — the gizmo's faint navy halo (~7,15,31).
    private func buildAtmosphere() {
        let sphere = SCNSphere(radius: 1.08)
        sphere.segmentCount = 64
        let material = SCNMaterial()
        // #3a7bff, premultiplied by the calibrated 0.10 factor above.
        let premultiply: CGFloat = 0.10
        material.diffuse.contents = UIColor(
            red: (0x3a / 255.0) * premultiply,
            green: (0x7b / 255.0) * premultiply,
            blue: (0xff / 255.0) * premultiply,
            alpha: 1.0)
        material.lightingModel = .constant
        material.transparency = 1.0
        // Render only the inside of the far side: the part in front of
        // the planet is culled, leaving just the halo ring beyond the
        // silhouette.
        material.cullMode = .front
        material.isDoubleSided = false
        material.blendMode = .add
        material.writesToDepthBuffer = false
        sphere.firstMaterial = material
        let node = atmosphereNode
        node.geometry = sphere
        node.name = "atmosphere"
        // Draw before the other transparent layers (borders, highlight,
        // ripples) so they always stay on top of the halo. The opaque
        // Earth still covers the middle of the shell.
        node.renderingOrder = -1
        scene.rootNode.addChildNode(node)
    }

    /// Live-swaps the sky texture between the 4096 runtime copy and
    /// the full 8K original (Settings toggle). Only the sky material's
    /// diffuse image changes — globe rotation, selection, highlight,
    /// ripples and camera are untouched. The image is decoded off the
    /// main thread, then applied on the main thread; a token guards
    /// against out-of-order completion if the toggle is flipped fast.
    func setSkyTexture(full8k: Bool) {
        guard full8k != full8kSkyEnabled, skyMaterial != nil else { return }
        full8kSkyEnabled = full8k
        skyLoadToken += 1
        let token = skyLoadToken
        let resourceName = full8k
            ? GlobeScene.milkyWay8kResourceName
            : GlobeScene.milkyWayResourceName
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let url = Bundle.main.url(forResource: resourceName,
                                            withExtension: "jpg"),
                  let image = UIImage(contentsOfFile: url.path) else {
                return
            }
            // Force decode off the main thread so applying the texture
            // does not hitch the drag.
            _ = image.cgImage?.dataProvider?.data
            DispatchQueue.main.async {
                guard let self, token == self.skyLoadToken else { return }
                self.skyMaterial?.diffuse.contents = image
                self.skyMaterial?.diffuse.mipFilter = .linear
                self.skyMaterial?.diffuse.minificationFilter = .linear
                self.skyMaterial?.diffuse.magnificationFilter = .linear
            }
        }
    }

    // MARK: - Stars (rotate WITH the globe, tiny pinpoints)

    /// Andy's real Milky Way image. Default runtime texture is a
    /// 4096×2048 copy (the 8K decode/upload was a likely source of
    /// drag-time lag); the full 8192×4096 original is bundled too
    /// and can be enabled in Settings ("Full 8K sky").
    static let milkyWayResourceName = "milky-way-4096"
    static let milkyWay8kResourceName = "milky-way-8k"

    /// Wraps Andy's Milky Way image around the sky: a large inner
    /// sphere (r=40, well beyond the atmosphere and point stars),
    /// back faces only, unlit. Parented INSIDE the globe node so the
    /// sky rotates with the planet, exactly like the gizmo.
    private func buildMilkyWay(full8k: Bool) {
        full8kSkyEnabled = full8k
        let resourceName = full8k
            ? GlobeScene.milkyWay8kResourceName
            : GlobeScene.milkyWayResourceName
        guard let url = Bundle.main.url(
                forResource: resourceName,
                withExtension: "jpg"),
              let image = UIImage(contentsOfFile: url.path) else {
            return
        }
        let sphere = SCNSphere(radius: 40)
        sphere.segmentCount = 64
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.diffuse.mipFilter = .linear
        material.diffuse.minificationFilter = .linear
        material.diffuse.magnificationFilter = .linear
        material.lightingModel = .constant
        material.cullMode = .front
        material.isDoubleSided = false
        material.writesToDepthBuffer = false
        sphere.firstMaterial = material
        skyMaterial = material
        let node = SCNNode(geometry: sphere)
        node.name = "milkyWay"
        // Behind everything: globe and atmosphere draw over it.
        node.renderingOrder = -2
        globeNode.addChildNode(node)
    }

    /// Decorative starfield matched to the gizmo inspection: tiny steady
    /// pinpoints (bright cores ~1/125–1/250 of the globe diameter),
    /// roughly 80–150 visible in frame with only ~16–21 bright, the rest
    /// faint; mostly neutral white/gray, some pale blue, a few faint
    /// warm; no twinkle. Parented INSIDE the globe node on a shell of
    /// radius 18–36 (inside the r=40 Milky Way shell), so the sky rotates rigidly with the planet
    /// like the gizmo — deliberately not astronomically fixed.
    ///
    /// Stars are merged quads (one geometry per colour/brightness
    /// bucket) tangent to the shell and facing the centre; from the
    /// camera near the centre they read as small soft discs. Additive
    /// blending, no depth writes, depth-tested so the Earth occludes
    /// the stars behind it.
    private func buildStars() {
        struct Bucket {
            let count: Int
            let tint: UIColor
            let alpha: CGFloat
            /// Full sprite width as a fraction of the star's shell radius.
            let sizeRange: ClosedRange<CGFloat>
        }
        // ~320 total on the whole shell → ~half in the visible
        // hemisphere, minus those hidden behind the globe ≈ 80–150.
        // Bright bucket: 32 total → ~16 visible.
        let buckets: [Bucket] = [
            // Faint neutral white/gray majority.
            Bucket(count: 224,
                   tint: UIColor(white: 0.92, alpha: 1.0),
                   alpha: 0.28,
                   sizeRange: 0.0025...0.005),
            // Pale blue.
            Bucket(count: 48,
                   tint: UIColor(red: 0.70, green: 0.85, blue: 1.0, alpha: 1.0),
                   alpha: 0.35,
                   sizeRange: 0.0025...0.005),
            // Faint warm.
            Bucket(count: 16,
                   tint: UIColor(red: 1.0, green: 0.90, blue: 0.70, alpha: 1.0),
                   alpha: 0.30,
                   sizeRange: 0.0025...0.005),
            // The few bright pinpoints.
            Bucket(count: 32,
                   tint: UIColor(white: 1.0, alpha: 1.0),
                   alpha: 0.70,
                   sizeRange: 0.006...0.010),
        ]

        let starTexture = GlobeScene.starSpriteTexture()
        for bucket in buckets {
            var vertices: [SCNVector3] = []
            var uvs: [CGPoint] = []
            var indices: [Int32] = []
            vertices.reserveCapacity(bucket.count * 4)
            uvs.reserveCapacity(bucket.count * 4)
            indices.reserveCapacity(bucket.count * 6)

            for _ in 0..<bucket.count {
                let radius = Float.random(in: 18...36)
                // Uniform random direction (asin method, as in the gizmo).
                let theta = 2 * Float.pi * Float.random(in: 0...1)
                let z = 2 * Float.random(in: 0...1) - 1
                let r = sqrt(max(0, 1 - z * z))
                let normal = SCNVector3(r * cos(theta), r * sin(theta), z)
                let centre = SCNVector3(normal.x * radius,
                                        normal.y * radius,
                                        normal.z * radius)
                // Tangent basis on the shell at this star.
                let up = abs(normal.y) > 0.9
                    ? SCNVector3(1, 0, 0) : SCNVector3(0, 1, 0)
                var tangent = SCNVector3(
                    up.y * normal.z - up.z * normal.y,
                    up.z * normal.x - up.x * normal.z,
                    up.x * normal.y - up.y * normal.x)
                let tLength = sqrt(tangent.x * tangent.x
                                   + tangent.y * tangent.y
                                   + tangent.z * tangent.z)
                tangent = SCNVector3(tangent.x / tLength,
                                     tangent.y / tLength,
                                     tangent.z / tLength)
                let bitangent = SCNVector3(
                    normal.y * tangent.z - normal.z * tangent.y,
                    normal.z * tangent.x - normal.x * tangent.z,
                    normal.x * tangent.y - normal.y * tangent.x)

                let half = radius * Float(CGFloat.random(in: bucket.sizeRange)) / 2
                let base = Int32(vertices.count)
                for (su, sv) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                    vertices.append(SCNVector3(
                        centre.x + (tangent.x * su + bitangent.x * sv) * half,
                        centre.y + (tangent.y * su + bitangent.y * sv) * half,
                        centre.z + (tangent.z * su + bitangent.z * sv) * half))
                    uvs.append(CGPoint(x: CGFloat(su + 1) / 2, y: CGFloat(sv + 1) / 2))
                }
                indices.append(contentsOf: [base, base + 1, base + 2,
                                            base, base + 2, base + 3])
            }

            let vertexSource = SCNGeometrySource(vertices: vertices)
            let uvSource = SCNGeometrySource(textureCoordinates: uvs)
            let element = SCNGeometryElement(indices: indices,
                                             primitiveType: .triangles)
            let geometry = SCNGeometry(sources: [vertexSource, uvSource],
                                       elements: [element])
            let material = SCNMaterial()
            material.diffuse.contents = starTexture
            material.multiply.contents = bucket.tint
            material.lightingModel = .constant
            material.blendMode = .add
            material.transparency = bucket.alpha
            material.isDoubleSided = true
            material.writesToDepthBuffer = false
            geometry.firstMaterial = material
            let node = SCNNode(geometry: geometry)
            node.name = "stars"
            node.renderingOrder = -1
            // Inside the globe node: the sky rotates with the planet.
            globeNode.addChildNode(node)
        }
    }

    // MARK: - Generated textures

    /// A small soft white radial-gradient disc, used as the sprite for
    /// the stars and ripple glow (additive blending makes it glow).
    static func starSpriteTexture() -> UIImage {
        let size = CGSize(width: 64, height: 64)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            let ctx = context.cgContext
            let colors = [
                UIColor(white: 1.0, alpha: 1.0).cgColor,
                UIColor(white: 1.0, alpha: 0.4).cgColor,
                UIColor(white: 1.0, alpha: 0.0).cgColor
            ] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: colors,
                                      locations: [0.0, 0.35, 1.0])!
            ctx.drawRadialGradient(gradient,
                                   startCenter: CGPoint(x: 32, y: 32), startRadius: 0,
                                   endCenter: CGPoint(x: 32, y: 32), endRadius: 32,
                                   options: [])
        }
    }
}
