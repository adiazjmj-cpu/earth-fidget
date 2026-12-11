import SwiftUI
import UIKit

// MARK: - Loading pill

/// Shown while borders parse, independent of chrome visibility
/// (gizmo loading pill).
struct LoadingPill: View {
    var body: some View {
        LiquidGlassPanel(radius: 9999) {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(.white)
                Text("Loading countries…")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
    }
}

// MARK: - Chevron hint

/// Small bouncing ▼ hint after chrome has been revealed once and
/// hidden again. Tap or swipe down to bring the selector back.
struct ChevronHint: View {
    var onShow: () -> Void
    @State private var bouncing = false

    var body: some View {
        Image(systemName: "chevron.down")
            // Andy 2026-12-08: smaller and higher.
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 34, height: 24)
            .earthGlass(.capsule, interactive: true)
            .shadow(color: .black.opacity(0.5), radius: 4, y: 2)
            .offset(y: (bouncing ? 3 : 0) - 6)
            .contentShape(Rectangle())
            .onTapGesture { onShow() }
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onEnded { value in
                        if value.translation.height > 24 { onShow() }
                    }
            )
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7)
                    .repeatForever(autoreverses: true)) {
                    bouncing = true
                }
            }
            .accessibilityLabel("Show mode selector")
    }
}

// MARK: - Mode selector

/// Liquid-glass pill with Explore / Learn Flags and the sliding,
/// squishing half-width selector behind the buttons (gizmo spec:
/// rgba(159,216,255,0.28), overshoot slide, pillSquish).
struct ModeSelector: View {
    var mode: AppMode
    var onSwitch: (AppMode) -> Void
    var onSwipeUpHide: () -> Void

    @State private var squishX: CGFloat = 1
    @State private var squishY: CGFloat = 1

    var body: some View {
        // No GlassEffectContainer wrapper: it let the glass
        // composite over the selector/text (Andy 2026-12-08).
        // Glass is background only; selector + buttons on top.
        LiquidGlassPanel(radius: 9999, interactive: true) {
            GeometryReader { geo in
                let halfWidth = geo.size.width / 2
                ZStack {
                    // Sliding selector behind the buttons.
                    Capsule()
                        .fill(Color(red: 159 / 255, green: 216 / 255,
                                    blue: 1.0).opacity(0.28))
                        .overlay(
                            Capsule().stroke(
                                Color(red: 159 / 255, green: 216 / 255,
                                      blue: 1.0).opacity(0.25),
                                lineWidth: 1)
                        )
                        .frame(width: halfWidth - 4,
                               height: geo.size.height - 6)
                        .scaleEffect(x: squishX, y: squishY)
                        .position(
                            x: mode == .explore
                                ? halfWidth / 2 + 2
                                : halfWidth + halfWidth / 2 - 2,
                            y: geo.size.height / 2)
                        .animation(
                            .spring(response: 0.5, dampingFraction: 0.62),
                            value: mode)
                        .zIndex(0)

                    HStack(spacing: 0) {
                        modeButton(title: "🌍 Explore", target: .explore)
                        modeButton(title: "📍 Learn Flags", target: .quiz)
                    }
                    .zIndex(1)
                }
            }
            // Andy 2026-12-08: smaller top slider (was 300x48).
            .frame(width: 264, height: 38)
        }
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.height < -40 {
                        onSwipeUpHide()
                    }
                }
        )
        .onChange(of: mode) { _, _ in
            // pillSquish squash-and-stretch replay on switch.
            squishX = 1.18
            squishY = 0.82
            withAnimation(.spring(response: 0.5, dampingFraction: 0.55)) {
                squishX = 1
                squishY = 1
            }
        }
    }

    private func modeButton(title: String, target: AppMode) -> some View {
        Button {
            if mode != target { onSwitch(target) }
        } label: {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Quiz card

private struct CardFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

private struct WindowFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

/// Reliable global-frame reporter. PreferenceKey reporting from
/// background GeometryReaders only ever delivered `.zero` in
/// this hierarchy (simulator console proof 2026-12-08), so the
/// measured hole and the learn-window camera offset never
/// happened on device. An overlay GeometryReader with
/// onAppear/onChange fires with the true frame.
private struct FrameReporter: View {
    var action: (CGRect) -> Void
    var body: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { action(geo.frame(in: .global)) }
                .onChange(of: geo.frame(in: .global)) { _, frame in
                    action(frame)
                }
        }
        .allowsHitTesting(false)
    }
}

/// Learn Flags card. Always present in quiz mode. After an answer,
/// the flag shrinks to an 84pt left column and the clear learn
/// window appears on the right as a real even-odd hole through the
/// glass, measured from the window rect against the card rect.
struct QuizCard: View {
    var question: QuizQuestion
    var bridge: GlobeBridge
    var onAnswer: (Country) -> Void
    var onNext: () -> Void
    var onRecentre: () -> Void
    /// Reports the learn window's global frame once measured after
    /// an answer, so the country can be centred in the window.
    var onWindowFrame: (CGRect) -> Void

    @State private var cardFrame: CGRect = .zero
    @State private var windowFrame: CGRect = .zero
    @State private var hole: CGRect?
    @State private var lastDragTranslation: CGSize = .zero
    @State private var lastMagnification: CGFloat = 1
    @State private var feedbackScale: CGFloat = 0.6

    /// Deterministic hole estimate from gizmo geometry (card
    /// max340, padding16, flag column 82 + spacing10, window
    /// x108 w216 h135 on a 340 card, y~50) so the very first
    /// answered frame already has the hole punched; the measured
    /// preference rect then replaces it exactly.
    private var estimatedHole: CGRect? {
        guard question.picked != nil, cardFrame.width > 0 else {
            return nil
        }
        let windowWidth = cardFrame.width - 32 - 82 - 10
        guard windowWidth > 0 else { return nil }
        let windowHeight = min(140, windowWidth * 10 / 16)
        let rowHeight = max(96, windowHeight)
        return CGRect(x: 108, y: 50 + (rowHeight - windowHeight) / 2,
                      width: windowWidth, height: windowHeight)
    }

    var body: some View {
        LiquidGlassPanel(radius: 32, hole: hole ?? estimatedHole,
                         expectsHole: question.picked != nil,
                         forceThinnedHoleGlass: true) {
            VStack(spacing: 12) {
                Text("Which country is this?")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 3, y: 1)

                if question.picked == nil {
                    Text(question.correct.flagEmoji)
                        .font(.system(size: 84))
                        .frame(height: 96)
                } else {
                    HStack(alignment: .center, spacing: 10) {
                        Button(action: onRecentre) {
                            // Gizmo flag ~84pt wide in the answered
                            // row, slightly overlapping the window.
                            Text(question.correct.flagEmoji)
                                .font(.system(size: 84))
                                .frame(width: 82, height: 96)
                                .fixedSize()
                        }
                        .zIndex(1)
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            "Re-centre on \(question.correct.localizedName)")

                        learnWindow
                    }
                }

                answerGrid

                if let isCorrect = question.isCorrect {
                    feedback(isCorrect: isCorrect)
                    Button(action: onNext) {
                        Text("Next flag →")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background {
                                if #available(iOS 26.0, *) {
                                    Color.clear
                                } else {
                                    Color(red: 0x22 / 255,
                                          green: 0x27 / 255,
                                          blue: 0xf5 / 255)
                                        .clipShape(RoundedRectangle(
                                            cornerRadius: 16,
                                            style: .continuous))
                                }
                            }
                    }
                    .earthGlassButton(
                        prominent: true,
                        tint: Color(red: 0x22 / 255, green: 0x27 / 255,
                                    blue: 0xf5 / 255))
                }
            }
            .padding(16)
            .frame(maxWidth: 340)
        }
        .overlay {
            FrameReporter { frame in
                if frame != cardFrame {
                    cardFrame = frame
                    updateHole()
                }
            }
        }
        .onChange(of: question.picked?.name) { _, picked in
            if picked == nil {
                hole = nil
                windowFrame = .zero
            } else {
                // Card grows upward on answer; re-report the final
                // measured window once layout settles so the hole
                // and camera offset use the true final rect, not
                // an intermediate animation frame.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    guard question.picked != nil,
                          windowFrame != .zero else { return }
                    updateHole()
                    onWindowFrame(windowFrame)
                }
            }
        }
        .overlay {
            if question.isCorrect == true {
                CelebrationBurst(seed: question.correct.name)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: question.picked?.name)
    }

    private func updateHole() {
        guard question.picked != nil,
              cardFrame != .zero, windowFrame != .zero else {
            if question.picked == nil { hole = nil }
            return
        }
        // Unanimated: the card-growth animation must not drag
        // the glass gap behind the window rect (glass over the
        // window mid-animation reads as an obstructed cutout).
        let measured = CGRect(
            x: windowFrame.minX - cardFrame.minX,
            y: windowFrame.minY - cardFrame.minY,
            width: windowFrame.width,
            height: windowFrame.height)
        // Reject stale/implausible measurements (animation frames):
        // a bad hole must never blank the overlay glass.
        guard measured.minX >= -1, measured.minY >= -1,
              measured.maxX <= cardFrame.width + 1,
              measured.maxY <= cardFrame.height + 1,
              measured.width < cardFrame.width * 0.9,
              measured.height < cardFrame.height * 0.9 else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            hole = measured
        }
    }

    /// The clear window: transparent placeholder (the hole in the
    /// glass shows the globe), faint border, drag rotates the globe
    /// and pinch zooms, exactly like dragging the globe itself.
    private var learnWindow: some View {
        Color.clear
            .aspectRatio(16 / 10, contentMode: .fit)
            .frame(maxHeight: 140)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.white.opacity(0.25), lineWidth: 1)
            )
            .overlay {
                FrameReporter { frame in
                    if frame != windowFrame {
                        windowFrame = frame
                        updateHole()
                        if question.picked != nil, frame != .zero {
                            onWindowFrame(frame)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let dx = value.translation.width
                                - lastDragTranslation.width
                            let dy = value.translation.height
                                - lastDragTranslation.height
                            lastDragTranslation = value.translation
                            bridge.dragBy(dx: Double(dx), dy: Double(dy))
                        }
                        .onEnded { _ in lastDragTranslation = .zero },
                    MagnificationGesture()
                        .onChanged { value in
                            guard value > 0, lastMagnification > 0 else {
                                return
                            }
                            let delta = value / lastMagnification
                            lastMagnification = value
                            if delta > 0 {
                                bridge.zoomBy(ratio: Double(1 / delta))
                            }
                        }
                        .onEnded { _ in lastMagnification = 1 }
                )
            )
            .accessibilityLabel("Globe window. Drag to spin, pinch to zoom.")
    }

    private var answerGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10),
                      GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            ForEach(question.options) { option in
                answerButton(option)
            }
        }
    }

    private func answerButton(_ option: Country) -> some View {
        let picked = question.picked
        let isCorrectOption = option.name == question.correct.name
        let isPicked = picked?.name == option.name
        let background: Color = {
            guard picked != nil else {
                return Color.white.opacity(0.05)
            }
            if isCorrectOption {
                // Solid green, gizmo-like (was 0.28 alpha, which
                // read greyed-out behind the glass).
                return Color(red: 46 / 255, green: 160 / 255,
                             blue: 67 / 255)
            }
            if isPicked {
                return Color(red: 210 / 255, green: 45 / 255,
                             blue: 32 / 255)
            }
            return Color.white.opacity(0.10)
        }()
        let prefix: String = {
            guard isPicked else { return "" }
            return isCorrectOption ? "✅ " : "❌ "
        }()

        return Button {
            onAnswer(option)
        } label: {
            Text(prefix + option.localizedName
                 + (option.isDisputed ? " ꙳" : ""))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                .lineLimit(2)
                // Andy 2026-12-08: full country names must fit,
                // no minimum font size, buttons equally sized.
                .minimumScaleFactor(0.35)
                .allowsTightening(true)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 50,
                       maxHeight: 50)
                .padding(.horizontal, 8)
                // Andy 2026-12-08: no .buttonStyle(.glass) here —
                // its inner highlight rim between button edge and
                // word is unwanted. Custom background instead:
                // very translucent fill, single subtle OUTER border
                // only, no inner rim/highlight ring around text.
                // Correct/wrong fills unchanged.
                .background {
                    RoundedRectangle(cornerRadius: 14,
                                     style: .continuous)
                        .fill(background)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14,
                                             style: .continuous)
                                .stroke(Color.white.opacity(0.18),
                                        lineWidth: 1)
                        )
                }
        }
        .buttonStyle(.plain)
        // NOT .disabled: SwiftUI dims disabled labels, which made
        // chosen answers look greyed behind the glass (Andy
        // 2026-12-08). Block touches instead; labels stay full
        // white opacity, in front of the glass like pre-answer.
        .allowsHitTesting(picked == nil)
        .opacity(1)
    }

    @ViewBuilder
    private func feedback(isCorrect: Bool) -> some View {
        if isCorrect {
            Text("Correct!")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Color(red: 0x75 / 255, green: 0xf9 / 255,
                                       blue: 0x4c / 255))
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                .scaleEffect(feedbackScale)
                .onAppear {
                    // celebratePop: 0.6 -> 1.15 -> 1.0
                    feedbackScale = 0.6
                    withAnimation(.spring(response: 0.28,
                                          dampingFraction: 0.55)) {
                        feedbackScale = 1.15
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                        withAnimation(.spring(response: 0.25,
                                              dampingFraction: 0.7)) {
                            feedbackScale = 1.0
                        }
                    }
                }
        } else {
            Text("That was \(question.correct.localizedName)")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color(red: 0xff / 255, green: 0x6b / 255,
                                       blue: 0x5e / 255))
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                .multilineTextAlignment(.center)
        }
    }
}

/// 18-particle emoji burst on a correct answer (gizmo
/// CelebrationBurst), deterministic per country.
struct CelebrationBurst: View {
    var seed: String
    @State private var animate = false

    private var particles: [(emoji: String, dx: CGFloat, dy: CGFloat,
                             delay: Double)] {
        let emojis = ["🎉", "⭐️", "✨", "🎊", "💫", "🌟"]
        var hash = 0
        for scalar in seed.unicodeScalars { hash = hash &* 31 &+ Int(scalar.value) }
        var rng = SeededRNG(seed: UInt64(bitPattern: Int64(hash)))
        return (0..<18).map { i in
            let angle = Double(i) / 18 * 2 * Double.pi
                + Double.random(in: -0.25...0.25, using: &rng)
            let distance = CGFloat.random(in: 70...150, using: &rng)
            return (emojis[i % emojis.count],
                    CGFloat(cos(angle)) * distance,
                    CGFloat(sin(angle)) * distance - 30,
                    Double.random(in: 0...0.12, using: &rng))
        }
    }

    var body: some View {
        ZStack {
            ForEach(Array(particles.enumerated()), id: \.offset) { _, p in
                Text(p.emoji)
                    .font(.system(size: 22))
                    .offset(x: animate ? p.dx : 0,
                            y: animate ? p.dy : 0)
                    .opacity(animate ? 0 : 1)
                    .scaleEffect(animate ? 1.15 : 0.5)
                    .animation(
                        .easeOut(duration: 0.95).delay(p.delay),
                        value: animate)
            }
        }
        .onAppear {
            animate = false
            DispatchQueue.main.async { animate = true }
        }
    }
}

/// Tiny deterministic RNG for the celebration burst.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9e3779b97f4a7c15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

// MARK: - Passport icon

/// Emoji-style passport booklet, drawn as a vector so it stays
/// crisp at button size: navy cover, gold foil globe emblem and
/// text lines, darker spine, soft sheen. (No SF Symbol depicts
/// an actual passport booklet; 🛂 is the passport-control sign.)
struct PassportIconView: View {
    var width: CGFloat = 25

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let gold = Color(red: 0.92, green: 0.76, blue: 0.36)
            let goldLight = Color(red: 1.0, green: 0.88, blue: 0.55)
            let cover = Path(roundedRect: CGRect(x: 0, y: 0,
                                                 width: w, height: h),
                             cornerRadius: w * 0.14)
            // Page edges peeking out on the right/bottom.
            let pages = Path(roundedRect: CGRect(x: w * 0.06, y: h * 0.03,
                                                 width: w * 0.94,
                                                 height: h * 0.97),
                             cornerRadius: w * 0.14)
            context.fill(pages, with: .color(Color(red: 0.96,
                                                   green: 0.94,
                                                   blue: 0.88)))
            // Navy cover with a gentle top-left light.
            context.fill(cover, with: .linearGradient(
                Gradient(colors: [Color(red: 0.13, green: 0.27,
                                        blue: 0.52),
                                  Color(red: 0.05, green: 0.12,
                                        blue: 0.30)]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: w, y: h)))
            // Spine shading down the left edge.
            context.clip(to: cover)
            context.fill(Path(CGRect(x: 0, y: 0, width: w * 0.16,
                                     height: h)),
                         with: .color(.black.opacity(0.28)))
            context.fill(Path(CGRect(x: w * 0.16, y: 0,
                                     width: max(0.7, w * 0.03),
                                     height: h)),
                         with: .color(.white.opacity(0.18)))
            // Diagonal sheen.
            var sheen = Path()
            sheen.move(to: CGPoint(x: w * 0.30, y: 0))
            sheen.addLine(to: CGPoint(x: w * 0.62, y: 0))
            sheen.addLine(to: CGPoint(x: w * 0.28, y: h))
            sheen.addLine(to: CGPoint(x: 0, y: h))
            sheen.closeSubpath()
            context.fill(sheen, with: .color(.white.opacity(0.07)))
            context.clip(to: Path(CGRect(x: -w, y: -h,
                                         width: w * 3, height: h * 3)))
            // Gold cover border.
            context.stroke(cover, with: .color(gold.opacity(0.55)),
                           lineWidth: max(0.8, w * 0.035))

            // "PASSPORT" line above the emblem.
            let lineWidth = max(1.1, w * 0.055)
            func goldLine(_ y: CGFloat, _ x0: CGFloat, _ x1: CGFloat,
                          opacity: Double = 0.95) {
                var p = Path()
                p.move(to: CGPoint(x: w * x0, y: h * y))
                p.addLine(to: CGPoint(x: w * x1, y: h * y))
                context.stroke(p, with: .color(gold.opacity(opacity)),
                               style: StrokeStyle(lineWidth: lineWidth,
                                                  lineCap: .round))
            }
            goldLine(0.16, 0.34, 0.78)

            // Gold globe emblem: outer circle, meridians, equator.
            let centre = CGPoint(x: w * 0.56, y: h * 0.44)
            let r = w * 0.21
            let emblemWidth = max(0.9, w * 0.045)
            func stroke(_ path: Path, opacity: Double = 0.95) {
                context.stroke(path,
                               with: .color(goldLight.opacity(opacity)),
                               lineWidth: emblemWidth)
            }
            stroke(Path(ellipseIn: CGRect(x: centre.x - r,
                                          y: centre.y - r,
                                          width: r * 2, height: r * 2)))
            stroke(Path(ellipseIn: CGRect(x: centre.x - r * 0.45,
                                          y: centre.y - r,
                                          width: r * 0.9, height: r * 2)),
                   opacity: 0.8)
            var equator = Path()
            equator.move(to: CGPoint(x: centre.x - r, y: centre.y))
            equator.addLine(to: CGPoint(x: centre.x + r, y: centre.y))
            stroke(equator, opacity: 0.8)
            var axis = Path()
            axis.move(to: CGPoint(x: centre.x, y: centre.y - r))
            axis.addLine(to: CGPoint(x: centre.x, y: centre.y + r))
            stroke(axis, opacity: 0.55)

            // Two gold text lines under the emblem.
            goldLine(0.74, 0.36, 0.76)
            goldLine(0.84, 0.43, 0.69, opacity: 0.75)
        }
        .frame(width: width, height: width * 1.3)
        .accessibilityHidden(true)
    }
}

// MARK: - Passport overlay

/// Passport: stamps grouped by continent, red Reset (no
/// confirmation), miss-a-flag hint, empty state, credits with Copy.
struct PassportOverlay: View {
    @ObservedObject var store: PassportStore
    var borderData: BorderData
    var onClose: () -> Void

    @State private var copied = false

    private var creditsText: String {
        """
        Earth texture: NASA Earth Observatory (Blue Marble)
        Boundaries: Natural Earth (public domain)
        Milky Way: Solar System Scope, CC BY 4.0
        ꙳ marks a disputed territory.
        """
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .onTapGesture { onClose() }

            LiquidGlassPanel(radius: 32) {
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        PassportIconView(width: 22)
                            .shadow(color: .black.opacity(0.5),
                                    radius: 2, y: 1)
                        Text("My Passport")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.55),
                                    radius: 3, y: 1)
                        Spacer()
                        Button("Reset") { store.reset() }
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background {
                                if #available(iOS 26.0, *) {
                                    Color.clear
                                } else {
                                    Color.red.opacity(0.85)
                                        .clipShape(Capsule())
                                }
                            }
                            .earthGlassButton(tint: .red)
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 30, height: 30)
                                .earthGlass(.circle, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close passport")
                    }

                    Text("Miss a flag and its stamp disappears")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if store.stamps.isEmpty {
                                Text("No stamps yet!")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 24)
                            } else {
                                ForEach(store.groupedStamps(
                                    borderData: borderData),
                                        id: \.continent) { group in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(group.continent.uppercased())
                                            .font(.system(size: 11,
                                                          weight: .bold))
                                            .tracking(1.2)
                                            .foregroundStyle(
                                                .white.opacity(0.55))
                                        ForEach(group.countries) { country in
                                            HStack(spacing: 10) {
                                                Text(country.flagEmoji)
                                                    .font(.system(size: 22))
                                                Text(country.localizedName
                                                     + (country.isDisputed
                                                        ? " ꙳" : ""))
                                                    .font(.system(
                                                        size: 16,
                                                        weight: .medium))
                                                    .foregroundStyle(.white)
                                                Spacer()
                                            }
                                        }
                                    }
                                }
                            }

                            Divider().overlay(Color.white.opacity(0.2))

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("CREDITS")
                                        .font(.system(size: 11, weight: .bold))
                                        .tracking(1.2)
                                        .foregroundStyle(.white.opacity(0.55))
                                    Spacer()
                                    Button(copied ? "Copied" : "Copy") {
                                        UIPasteboard.general.string =
                                            creditsText
                                        copied = true
                                    }
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .buttonStyle(.plain)
                                }
                                Text(creditsText
                                        .replacingOccurrences(
                                            of: "\n꙳ marks a disputed territory.",
                                            with: ""))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white.opacity(0.8))
                                // Disclaimer-style: deliberately tiny
                                // and faint so it never obstructs
                                // attention (Andy 2026-12-08). No
                                // minimum-font convention applied.
                                Text("꙳ marks a disputed territory.")
                                    .font(.system(size: 8))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(18)
                .frame(maxWidth: 360)
                .frame(maxHeight: 620)
                // Legibility over clear glass (Andy: more
                // transparent, shadow instead of opaque backing).
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            }
            .padding(.horizontal, 20)
        }
        .transition(.opacity)
    }
}
