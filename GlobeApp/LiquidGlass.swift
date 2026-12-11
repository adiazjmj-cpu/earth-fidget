import SwiftUI

/// Earth Fidget glass surfaces.
///
/// Andy's decision (2026-12-08): support older phones, perfect
/// Liquid Glass on capable ones. Deployment target stays iOS 17;
/// on iOS 26+ every overlay uses Apple's native Liquid Glass
/// (`Glass.clear` variant — Andy wants it more transparent)
/// (`.glassEffect`, `.buttonStyle(.glass)` — see
/// `apple-liquid-glass-research-2026-12-08.md`), and below iOS 26
/// the frosted recreation of the gizmo's `LiquidGlassPanel`
/// (tint `#9fd8ff` 0.06, backdrop blur + saturate, sheen, frame)
/// is the fallback. One call site per overlay either way.
///
/// Quiz learn-window hole: Apple has no hole API. A native
/// `Glass.clear` even-odd Shape rendered clear in the simulator
/// but removed the cutout on Andy's device (2026-12-08), so do
/// NOT use `glassEffect` with a hole shape for the quiz card.
/// Thinned even-odd clipped layers restored the cutout but read
/// as merely transparent glass, not liquid glass (Andy
/// 2026-12-08). The quiz card therefore renders a full native
/// `Glass.clear` card, then cuts the window straight through it
/// with a destination-out mask AFTER the glass renders (Andy:
/// the glass need not recalculate its shape). Below iOS 26 the
/// thinned gizmo layers get the same mask. Other surfaces keep
/// native `Glass.clear` directly.

// MARK: - Glass shape kinds

enum EarthGlassKind {
    case capsule
    case circle
    case rounded(CGFloat)

    /// Corner radius for the frosted fallback.
    var fallbackRadius: CGFloat {
        switch self {
        case .capsule, .circle: return 200
        case .rounded(let radius): return radius
        }
    }
}

// MARK: - Glass modifier (native iOS 26+, frosted below)

struct EarthGlassModifier: ViewModifier {
    var kind: EarthGlassKind
    var interactive: Bool = false
    var tint: Color? = nil

    @available(iOS 26.0, *)
    private var glass: Glass {
        var glass = Glass.clear // Andy: more transparent
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            switch kind {
            case .capsule:
                content.glassEffect(glass, in: Capsule())
            case .circle:
                content.glassEffect(glass, in: Circle())
            case .rounded(let radius):
                content.glassEffect(
                    glass,
                    in: RoundedRectangle(cornerRadius: radius,
                                         style: .continuous))
            }
        } else {
            content.background {
                FrostedGlassBackground(radius: kind.fallbackRadius,
                                       hole: nil)
            }
        }
    }
}

extension View {
    /// Native Liquid Glass on iOS 26+, frosted gizmo glass below.
    /// Apply after padding/frame, per Apple's guidance.
    func earthGlass(_ kind: EarthGlassKind,
                    interactive: Bool = false,
                    tint: Color? = nil) -> some View {
        modifier(EarthGlassModifier(kind: kind,
                                    interactive: interactive,
                                    tint: tint))
    }

    /// `.buttonStyle(.glass)` / `.glassProminent` on iOS 26+,
    /// plain (caller supplies fallback background) below.
    func earthGlassButton(prominent: Bool = false,
                          tint: Color? = nil) -> some View {
        modifier(EarthGlassButtonModifier(prominent: prominent,
                                          tint: tint))
    }
}

struct EarthGlassButtonModifier: ViewModifier {
    var prominent: Bool = false
    var tint: Color? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                if let tint {
                    content.buttonStyle(.glassProminent).tint(tint)
                } else {
                    content.buttonStyle(.glassProminent)
                }
            } else if let tint {
                content.buttonStyle(.glass).tint(tint)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            content.buttonStyle(.plain)
        }
    }
}

/// `GlassEffectContainer` on iOS 26+ (single render pass, shapes
/// blend/morph), plain passthrough below.
struct EarthGlassContainer<Content: View>: View {
    var spacing: CGFloat? = nil
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

// MARK: - Panel (popup / quiz / passport / pill)

/// Glass panel behind overlay content. Radius 9999 = pill,
/// 32 = card (gizmo values). `hole` is the panel-local rect of
/// the quiz learn window, measured at runtime, never hard-coded.
///
/// Z-order (Andy 2026-12-08: slider text ended up BEHIND the
/// glass): on iOS 26 with no hole, `glassEffect` is applied
/// directly to the content view — Apple's intended usage, glass
/// behind that view's own content. Applying it to a `Color.clear`
/// in `.background` (and wrapping the slider in a
/// `GlassEffectContainer`) let the glass composite OVER the
/// selector/text. Do not revert to background glass. The hole
/// case keeps glass pieces in the background (there is no hole
/// API), non-hit-testable, with no container around them.
struct LiquidGlassPanel<Content: View>: View {
    var radius: CGFloat = 32
    var hole: CGRect? = nil
    /// True when a hole is coming (quiz answered) but not yet
    /// measured: NEVER fall back to whole-card glass in that
    /// state — that put glass over the learn window (Andy
    /// 2026-12-08, "literally nothing obstructing the view").
    var expectsHole: Bool = false
    var interactive: Bool = false
    /// Quiz card only: full liquid-glass card with the learn
    /// window cut through it by a destination-out mask. Native
    /// glass with a hole SHAPE removed the cutout on device
    /// (Andy 2026-12-08); masking after render does not ask the
    /// glass to recalculate its shape.
    var forceThinnedHoleGlass: Bool = false
    @ViewBuilder var content: Content

    private var effectiveRadius: CGFloat {
        min(radius, 200)
    }

    @available(iOS 26.0, *)
    private var glass: Glass {
        interactive ? Glass.clear.interactive() : Glass.clear
    }

    @ViewBuilder
    var body: some View {
        if forceThinnedHoleGlass {
            content
                .background {
                    LiquidHoleGlassBackground(radius: effectiveRadius,
                                              hole: hole)
                        .allowsHitTesting(false)
                }
        } else if #available(iOS 26.0, *) {
            if effectiveRadius >= 100, hole == nil {
                content.glassEffect(glass, in: Capsule())
            } else {
                content.glassEffect(
                    glass,
                    in: RoundedRectangle(cornerRadius: effectiveRadius,
                                         style: .continuous))
            }
        } else {
            content
                .background {
                    FrostedGlassBackground(radius: effectiveRadius,
                                           hole: hole)
                        .allowsHitTesting(false)
                }
        }
    }
}

// MARK: - Quiz card liquid glass with cut-through window

/// Full liquid-glass card with the learn window cut straight
/// through it. iOS 26+: native `Glass.clear` renders the whole
/// card (real refraction/lensing/specular), then a
/// destination-out mask punches the window out of the rendered
/// result — the glass never has to obey a hole shape, which is
/// what failed on device. Specular + chromatic edge strokes,
/// clipped even-odd so they never enter the window, sell the
/// liquid edge. Below iOS 26 the thinned gizmo layers take the
/// same mask.
struct LiquidHoleGlassBackground: View {
    var radius: CGFloat
    var hole: CGRect? = nil

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let validHole = validatedHole(in: size)
            ZStack {
                if #available(iOS 26.0, *) {
                    Color.clear
                        .frame(width: size.width, height: size.height)
                        .glassEffect(
                            .clear,
                            in: RoundedRectangle(
                                cornerRadius: radius,
                                style: .continuous))
                } else {
                    FrostedGlassBackground(radius: radius, hole: nil)
                }
                edgeHighlights(size: size, hole: validHole)
            }
            .frame(width: size.width, height: size.height)
            .compositingGroup()
            .mask {
                ZStack {
                    Rectangle().fill(Color.white)
                    if let validHole {
                        // Expand 2pt so no glass edge/lensing
                        // touches the window rect.
                        let h = validHole.insetBy(dx: -2, dy: -2)
                        RoundedRectangle(cornerRadius: 22,
                                         style: .continuous)
                            .fill(Color.black)
                            .frame(width: h.width, height: h.height)
                            .position(x: h.midX, y: h.midY)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
            }
            .shadow(color: .black.opacity(0.25), radius: 10, x: 0, y: 4)
        }
    }

    /// Same plausibility guard as GlassHoleShape: a stale or
    /// oversized measured hole must never blank the card.
    private func validatedHole(in size: CGSize) -> CGRect? {
        guard let hole,
              hole.width > 0, hole.height > 0,
              hole.width < size.width * 0.9,
              hole.height < size.height * 0.9,
              hole.minX >= -1, hole.minY >= -1,
              hole.maxX <= size.width + 1,
              hole.maxY <= size.height + 1
        else { return nil }
        return hole
    }

    /// Liquid edge: bright specular rim, faint cyan/magenta
    /// chromatic fringe offset either side, diagonal sheen.
    /// Even-odd clipped so nothing crosses into the window.
    private func edgeHighlights(size: CGSize,
                                hole: CGRect?) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.28), location: 0),
                        .init(color: .white.opacity(0.05), location: 0.4),
                        .init(color: .white.opacity(0), location: 1),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.cyan.opacity(0.20), lineWidth: 1)
                .offset(x: -1)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color(red: 1, green: 0.2, blue: 1)
                    .opacity(0.14), lineWidth: 1)
                .offset(x: 1)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(LinearGradient(
                    colors: [.white.opacity(0.65),
                             .white.opacity(0.12)],
                    startPoint: .top, endPoint: .bottom),
                    lineWidth: 1.2)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(
            GlassHoleShape(radius: radius,
                           hole: hole?.insetBy(dx: -2, dy: -2)),
            style: FillStyle(eoFill: true))
    }
}

// MARK: - Frosted fallback (iOS 17-25, gizmo recreation)

/// Pre-iOS 26 fallback, deliberately thinned (material 0.22,
/// tint `#9fd8ff` 0.04, sheen 0.12) so it matches the clear
/// native Liquid Glass Andy approved instead of reading opaque
/// frosted. The learn-window hole is an even-odd clip on the
/// wrapper around the layers, exactly like the gizmo.
struct FrostedGlassBackground: View {
    var radius: CGFloat
    var hole: CGRect? = nil

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                RoundedRectangle(cornerRadius: radius + 32,
                                 style: .continuous)
                    .fill(.ultraThinMaterial)
                    .opacity(0.22)
                    .saturation(1.5)
                    .overlay(
                        RoundedRectangle(cornerRadius: radius + 32,
                                         style: .continuous)
                            .fill(Color(red: 159 / 255, green: 216 / 255,
                                        blue: 1.0).opacity(0.04))
                    )
                    .frame(width: size.width + 64, height: size.height + 64)
                    .position(x: size.width / 2, y: size.height / 2)

                RoundedRectangle(cornerRadius: radius,
                                 style: .continuous)
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: .white.opacity(0.55), location: 0),
                                .init(color: .white.opacity(0.08), location: 0.45),
                                .init(color: .white.opacity(0), location: 1),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing)
                    )
                    .opacity(0.12)
                    .frame(width: size.width, height: size.height)
                    .position(x: size.width / 2, y: size.height / 2)

                RoundedRectangle(cornerRadius: radius,
                                 style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [.white.opacity(0.35),
                                     .white.opacity(0.08)],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                    .frame(width: size.width, height: size.height)
                    .position(x: size.width / 2, y: size.height / 2)

                RoundedRectangle(cornerRadius: radius,
                                 style: .continuous)
                    .stroke(Color(red: 159 / 255, green: 216 / 255,
                                  blue: 1.0).opacity(0.22),
                            lineWidth: 1)
                    .frame(width: size.width, height: size.height)
                    .position(x: size.width / 2, y: size.height / 2)
            }
            .frame(width: size.width, height: size.height)
            // Material/sheen layers clip reliably (unlike system
            // glass); hole expanded 2pt so no layer edge touches
            // the window rect.
            .clipShape(
                GlassHoleShape(
                    radius: radius,
                    hole: hole?.insetBy(dx: -2, dy: -2)),
                style: FillStyle(eoFill: true))
            .shadow(color: .black.opacity(0.25), radius: 10, x: 0, y: 4)
        }
    }
}

/// Panel rounded-rect path with an optional rounded-rect hole
/// punched out, radius 20 for the hole — the gizmo's
/// `roundedHolePath()`. The hole subpath is traversed in the
/// OPPOSITE direction to the outer rect, so it is a real hole
/// under both even-odd and nonzero fill rules (the system glass
/// renderer's fill rule for custom shapes is undocumented).
/// Used as the even-odd clip shape for the thinned quiz-card
/// layers and the frosted fallback. Never as a `glassEffect`
/// shape: that removed the cutout on device.
struct GlassHoleShape: Shape {
    var radius: CGFloat
    var hole: CGRect?

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(
            in: rect,
            cornerSize: CGSize(width: radius, height: radius),
            style: .continuous)
        // Validate against the actual panel bounds: a stale or
        // oversized measured hole must never blank the overlay
        // (Andy 2026-12-08 invisible-overlay regression).
        guard let hole,
              hole.width > 0, hole.height > 0,
              hole.width < rect.width * 0.9,
              hole.height < rect.height * 0.9
        else { return path }
        // Expand 4pt so layer edges stay outside the window.
        let h = hole.insetBy(dx: -4, dy: -4).intersection(rect)
        guard h.width > 0, h.height > 0 else { return path }
        let r = min(24, h.width / 2, h.height / 2)
        // Build a normal rounded rect, then mirror it about its
        // own vertical centreline. That reverses winding without
        // hand-built arcs (manual arc winding produced circular
        // blobs in the window corners, simulator 2026-12-08), so
        // the subpath is a real hole under nonzero and even-odd.
        var holePath = Path()
        holePath.addRoundedRect(
            in: h,
            cornerSize: CGSize(width: r, height: r),
            style: .continuous)
        let reversed = holePath.applying(
            CGAffineTransform(a: -1, b: 0, c: 0, d: 1,
                              tx: 2 * h.midX, ty: 0))
        path.addPath(reversed)
        return path
    }
}
