import SwiftUI

/// Root view: bare globe at launch (no chrome until the first
/// nation is tapped), liquid-glass mode selector, Explore nation
/// label popup, Learn Flags quiz card with learn-window cutout,
/// and passport — all per Andy's gizmo specs.
struct ContentView: View {

    @State private var borderData = BorderData()
    @State private var haptics = HapticsManager()
    @State private var bridge = GlobeBridge()
    @StateObject private var passport = PassportStore()
    @StateObject private var removeAds = RemoveAdsStore()
    @State private var quizEngine = QuizEngine()

    @State private var isReady = false
    @State private var mode: AppMode = .explore
    @State private var chromeVisible = false
    @State private var hasRevealedOnce = false
    @State private var popupCountry: Country?
    @State private var question: QuizQuestion?
    @State private var showPassport = false
    @State private var quizCardVisible = true
    /// Whether the current answered question has already flown to
    /// the learn window (window frame arrives after layout).
    @State private var learnFlown = false

    /// Settings: full 8K Milky Way sky. Default off (4096 runtime
    /// copy) so dragging/rumble stay smooth; persisted.
    @AppStorage("full8kSkyEnabled") private var full8kSkyEnabled = false
    @State private var showSettings = false
    @State private var autopilotRunning = false
    private var bannerHidden: Bool { removeAds.isPurchased }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                if isReady {
                    GlobeView(
                        borderData: borderData,
                        haptics: haptics,
                        full8kSky: full8kSkyEnabled,
                        mode: mode,
                        bannerVisible: !bannerHidden,
                        bridge: bridge,
                        onCountrySelected: handleExploreTap,
                        onQuizEmptySpaceTap: {
                            withAnimation(.easeOut(duration: 0.3)) {
                                quizCardVisible = false
                            }
                        },
                        onQuizEarthInteraction: {
                            if !quizCardVisible {
                                withAnimation(.easeOut(duration: 0.3)) {
                                    quizCardVisible = true
                                }
                            }
                        },
                        onAutopilotChanged: { running in
                            autopilotRunning = running
                        },
                        onAutopilotCountry: { country in
                            // Autopilot is for learning: show the
                            // same label as tapping the country.
                            popupCountry = country
                            hasRevealedOnce = true
                            withAnimation(.easeInOut(duration: 0.6)) {
                                chromeVisible = true
                            }
                        }
                    )
                    .ignoresSafeArea()
                    // Banner mode: globe shifted up so the
                    // bottom ad strip does not crowd it (Andy
                    // 2026-12-08); start zoom 5.1 in GlobeView.
                    .offset(y: bannerHidden
                            ? 0 : -AdConfig.bannerHeight / 2)
                }

                topChrome
                // Full-viewport size/centre (globe ignores safe
                // area): geo is the SAFE-AREA rect, whose centre
                // sits ~12pt below the true screen centre on
                // Andy's phone — using it left the answered
                // country visibly off-centre in the learn window.
                bottomCard(
                    screenSize: CGSize(
                        width: geo.size.width
                            + geo.safeAreaInsets.leading
                            + geo.safeAreaInsets.trailing,
                        height: geo.size.height
                            + geo.safeAreaInsets.top
                            + geo.safeAreaInsets.bottom),
                    viewportCentre: CGPoint(
                        x: (geo.size.width
                            + geo.safeAreaInsets.leading
                            + geo.safeAreaInsets.trailing) / 2,
                        y: (geo.size.height
                            + geo.safeAreaInsets.top
                            + geo.safeAreaInsets.bottom) / 2
                            - (bannerHidden ? 0 : AdConfig.bannerHeight / 2)))

                if showPassport {
                    PassportOverlay(store: passport,
                                    borderData: borderData) {
                        withAnimation(.easeOut(duration: 0.25)) {
                            showPassport = false
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !bannerHidden {
                    AdBannerStrip()
                }
            }
        }
        .task {
            let dataToLoad = borderData
            await Task.detached(priority: .userInitiated) {
                dataToLoad.load()
            }.value
            quizEngine.prepare(borderData: borderData)
            isReady = true
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(full8kSkyEnabled: $full8kSkyEnabled,
                         removeAds: removeAds,
                         autopilotRunning: autopilotRunning,
                         onToggleAutopilot: toggleAutopilot)
                .presentationDetents([.medium])
                .preferredColorScheme(.dark)
        }
    }

    // MARK: - Chrome (selector, gear, passport, loading, hint)

    private var topChrome: some View {
        // Tight spacing so the chevron hint sits higher
        // (Andy 2026-12-08: smaller and higher).
        VStack(spacing: 2) {
            ZStack {
                // Mode selector, centred. Hidden until first nation
                // tap: faded, slid up, non-interactive.
                ModeSelector(mode: mode,
                             onSwitch: switchMode,
                             onSwipeUpHide: {
                                 withAnimation(.easeInOut(duration: 0.6)) {
                                     chromeVisible = false
                                 }
                             })
                    .opacity(chromeVisible ? 1 : 0)
                    .offset(y: chromeVisible ? 0 : -24)
                    .allowsHitTesting(chromeVisible)

                HStack {
                    // Settings gear (our addition for the 8K toggle),
                    // always accessible.
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 20, weight: .medium))
                            // Andy 2026-12-08: ~80% more
                            // transparent; 40pt tap target below
                            // is unchanged.
                            .foregroundStyle(.white.opacity(0.2))
                            .shadow(color: .black.opacity(0.18),
                                    radius: 2, y: 1)
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Settings")

                    Spacer()

                    // Passport button: quiz only, after first answer
                    // ever (gizmo gating).
                    if mode == .quiz && passport.hasAnswered {
                        Button {
                            haptics.playLight()
                            withAnimation(.easeOut(duration: 0.25)) {
                                showPassport = true
                            }
                        } label: {
                            PassportIconView(width: 25)
                                .shadow(color: .black.opacity(0.65),
                                        radius: 3, y: 1)
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open passport")
                        .transition(.opacity)
                    }
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 12)

            if !isReady {
                LoadingPill()
                    .padding(.top, 40)
            } else if !chromeVisible && hasRevealedOnce {
                ChevronHint {
                    withAnimation(.easeInOut(duration: 0.6)) {
                        chromeVisible = true
                    }
                }
            }

            Spacer()
        }
        .animation(.easeInOut(duration: 0.6), value: chromeVisible)
    }

    // MARK: - Bottom card (Explore popup / Quiz card)

    @ViewBuilder
    private func bottomCard(screenSize: CGSize,
                            viewportCentre: CGPoint) -> some View {
        VStack {
            Spacer()
            if mode == .explore, let country = popupCountry {
                CountryCard(country: country,
                            onClose: {
                                // Andy 2026-12-08: X closes the
                                // label AND hides the top slider
                                // back to the bare globe (chevron
                                // hint returns, hasRevealedOnce).
                                popupCountry = nil
                                bridge.clearHighlight()
                                withAnimation(.easeInOut(duration: 0.6)) {
                                    chromeVisible = false
                                }
                            },
                            onRecentre: {
                                haptics.playLight()
                                bridge.stopAutopilot()
                                bridge.flyToCountry(country,
                                                    style: .explore)
                            })
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom)
                        .combined(with: .opacity))
            } else if mode == .quiz, quizCardVisible, let question {
                QuizCard(question: question,
                         bridge: bridge,
                         onAnswer: answer,
                         onNext: newQuestion,
                         onRecentre: {
                             haptics.playLight()
                             bridge.flyToCountry(question.correct,
                                                 style: .quiz)
                         },
                         onWindowFrame: { frame in
                             centreInLearnWindow(
                                 frame: frame,
                                 screenSize: screenSize,
                                 viewportCentre: viewportCentre)
                         })
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom)
                        .combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.3), value: popupCountry?.name)
        .animation(.easeOut(duration: 0.3), value: mode)
        .animation(.easeOut(duration: 0.3), value: quizCardVisible)
    }

    // MARK: - Actions

    /// First successful Explore country tap reveals chrome and
    /// opens the popup (gizmo onTapRef). Andy 2026-12-08: a
    /// single tap on empty space (ocean or off-globe) hides the
    /// selector and label together, back to fidget-only; the
    /// chevron hint brings the selector back.
    private func handleExploreTap(_ country: Country?) {
        guard mode == .explore else { return }
        if let country {
            popupCountry = country
            hasRevealedOnce = true
            withAnimation(.easeInOut(duration: 0.6)) {
                chromeVisible = true
            }
        } else {
            popupCountry = nil
            bridge.clearHighlight()
            withAnimation(.easeInOut(duration: 0.6)) {
                chromeVisible = false
            }
        }
    }

    /// Begin/Stop Autopilot (Andy 2026-12-09): closes Settings,
    /// then flies a truly random, non-duplicate country order,
    /// arcing back up to starting zoom between countries and
    /// dwelling briefly at each country's framing zoom.
    private func toggleAutopilot() {
        showSettings = false
        if autopilotRunning {
            bridge.stopAutopilot()
        } else {
            popupCountry = nil
            // Let the sheet finish dismissing before takeoff.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                bridge.beginAutopilot()
            }
        }
    }

    private func switchMode(_ newMode: AppMode) {
        guard newMode != mode else { return }
        bridge.stopAutopilot()
        mode = newMode
        popupCountry = nil
        bridge.clearHighlight()
        bridge.clearLearnFocusOffset()
        question = nil
        quizCardVisible = true
        learnFlown = false
        if newMode == .quiz {
            quizEngine.resetDeck()
            newQuestion()
        }
    }

    private func newQuestion() {
        quizCardVisible = true
        bridge.clearHighlight()
        bridge.clearLearnFocusOffset()
        learnFlown = false
        question = quizEngine.nextQuestion(
            knownNames: passport.knownNames)
    }

    private func answer(_ option: Country) {
        guard var current = question, current.picked == nil else { return }
        current.picked = option
        question = current
        let correct = option.name == current.correct.name
        passport.recordAnswer(correct: correct, country: current.correct)
        quizEngine.recordAnswer(correct: correct)
        if correct {
            haptics.playCorrect()
        } else {
            haptics.playWrong()
        }
        // Highlight + fly immediately on answer so they never
        // depend on the window measurement arriving; the camera
        // offset is applied/updated when the window is measured
        // (centreInLearnWindow), like the gizmo effect on picked.
        learnFlown = false
        bridge.flyToCountry(current.correct, style: .quiz)
    }

    /// Window measured after an answer: set camera view offset so
    /// the country centres in the window, then fly to it with the
    /// quiz highlight.
    private func centreInLearnWindow(frame: CGRect,
                                     screenSize: CGSize,
                                     viewportCentre: CGPoint) {
        // Hiding the quiz must not move the globe: ignore window
        // frame changes while hidden, keep camera exactly as-is.
        guard quizCardVisible else { return }
        guard mode == .quiz,
              let current = question,
              current.picked != nil,
              frame.width > 0 else { return }
        // Offset updates on EVERY measured frame (card grows on
        // answer; an intermediate rect must not stick). Fly only
        // once per question. Window frame is global, so compare
        // against the viewport's global centre, not size/2 (safe
        // area made those differ).
        let px = frame.midX - viewportCentre.x
        let py = frame.midY - viewportCentre.y
        bridge.setLearnFocusOffset(px: Double(px), py: Double(py),
                                   viewWidth: Double(screenSize.width),
                                   viewHeight: Double(screenSize.height))
        if !learnFlown {
            learnFlown = true
            bridge.flyToCountry(current.correct, style: .quiz)
        }
    }
}

/// Settings sheet. Placeholder home for future tweaks — add further
/// toggles as additional rows/sections in the list below.
struct SettingsView: View {

    @Binding var full8kSkyEnabled: Bool
    @ObservedObject var removeAds: RemoveAdsStore
    var autopilotRunning: Bool = false
    var onToggleAutopilot: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onToggleAutopilot()
                    } label: {
                        Label(autopilotRunning
                              ? "Stop Autopilot" : "Begin Autopilot",
                              systemImage: autopilotRunning
                              ? "stop.circle" : "paperplane.circle")
                    }
                    Text("Flies to countries in a truly random order, arcing back up to the starting height between each. Touch the globe to stop.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Autopilot")
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Full 8K sky", isOn: $full8kSkyEnabled)
                        Text("Sharper Milky Way. May make dragging less smooth.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("Sky")
                }

                Section {
                    if removeAds.isPurchased {
                        Label("Ads removed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button {
                            Task { await removeAds.purchase() }
                        } label: {
                            HStack {
                                Text("Remove Ads")
                                Spacer()
                                if removeAds.isWorking {
                                    ProgressView()
                                } else {
                                    Text(removeAds.displayPrice)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(removeAds.isWorking)
                        Text("One-time purchase. Removes the bottom banner forever.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button("Restore Purchases") {
                        Task { await removeAds.restore() }
                    }
                    .disabled(removeAds.isWorking)
                    if let status = removeAds.statusMessage {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Ads")
                }
            }
            .task { await removeAds.refresh() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
