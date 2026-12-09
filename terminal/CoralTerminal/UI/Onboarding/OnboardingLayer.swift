import SwiftUI

/// The first run over the whole window (`OnboardingFlow`): the canvas with a soft coral glow, and in its middle the
/// 800 × 520 card with the step and its footer. Steps slide the way you go (Reduce Motion: a cross-fade); the card
/// sinks and fades on the last Return, and the window under it is already on the first project.
struct OnboardingLayer: View {
    let flow: OnboardingFlow

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = CGSize(width: 800, height: 520)
    /// The icon the intro ends on and Welcome starts with.
    static let iconID = "terminal-icon"

    @Namespace private var icon

    var body: some View {
        ZStack {
            Theme.canvas
            RadialGradient(colors: [Theme.coral.opacity(0.10), .clear], center: .center, startRadius: 40, endRadius: 620)
            card
                .scaleEffect(flow.leaving && !reduceMotion ? 0.94 : 1)
                .offset(y: flow.leaving && !reduceMotion ? 10 : 0)
        }
        .opacity(flow.leaving ? 0 : 1)
        .animation(.easeIn(duration: OnboardingFlow.leaveDuration), value: flow.leaving)
        .contentShape(.rect)
        // Nothing under it takes a click.
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("Welcome to Coral Terminal")
        .task { await flow.loadFolders() }
        .onAppear { flow.catalog.refresh() }
    }

    private var card: some View {
        VStack(spacing: 0) {
            ZStack {
                if flow.introPlaying {
                    // Gone at once when it ends: Welcome's icon takes over from the same place and size.
                    OnboardingIntro(icon: icon) {
                        withAnimation(.spring(response: 0.75, dampingFraction: 0.82)) { flow.endIntro() }
                    }
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
                } else {
                    stepView
                        .id(flow.step)
                        .transition(stepTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            if !flow.introPlaying {
                OnboardingFooter(flow: flow)
                    .transition(.opacity.animation(Motion.standard.delay(0.3)))
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Theme.card, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .shadow(color: Theme.popoverShadow, radius: 30, y: 12)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.88), value: flow.step)
        .animation(.easeOut(duration: 0.3), value: flow.introPlaying)
    }

    @ViewBuilder
    private var stepView: some View {
        switch flow.step {
        case .welcome: WelcomeStep(flow: flow, icon: icon)
        case .agent: AgentStep(flow: flow)
        case .projects: ProjectsStep(flow: flow)
        case .face: FaceStep(flow: flow)
        case .status: StatusStep(flow: flow)
        case .ready: ReadyStep(flow: flow)
        }
    }

    /// In from the side you're heading to, out the other way.
    private var stepTransition: AnyTransition {
        // Out of the intro nothing slides: the icon flies on its own.
        if flow.cameFromIntro { return .identity }
        guard !reduceMotion else { return .opacity }
        let edge: CGFloat = flow.forward ? 40 : -40
        return .asymmetric(insertion: .offset(x: edge).combined(with: .opacity),
                           removal: .offset(x: -edge).combined(with: .opacity))
    }
}

/// Back, the progress dots, and the step's buttons (Esc skips, Return continues).
struct OnboardingFooter: View {
    let flow: OnboardingFlow

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.cardHairline).frame(height: 1)
            HStack(spacing: 14) {
                if flow.stepIndex > 0 {
                    Button { flow.back() } label: {
                        Icon(.arrowRight, size: 12, lineWidth: 2)
                            .rotationEffect(.degrees(180))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 26, height: 26)
                            .background(Theme.overlay(0.06), in: .circle)
                            .overlay(Circle().strokeBorder(Theme.hairline(0.08), lineWidth: 1))
                            .contentShape(.circle)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Back")
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                progress
                Spacer()
                if let secondary {
                    CTButton(secondary, key: "esc") { flow.skip() }
                        .transition(.opacity)
                }
                CTButton(primaryTitle, key: "↵", style: .coral) { flow.primary() }
                    .animation(Motion.standard, value: primaryTitle)
            }
            .padding(.horizontal, 20)
            .frame(height: 56)
        }
        .animation(Motion.standard, value: flow.stepIndex)
    }

    /// One dot per step; the current one stretches into a bar that slides along.
    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(Array(flow.steps.enumerated()), id: \.element) { index, _ in
                Capsule()
                    .fill(index == flow.stepIndex ? Theme.textPrimary : Theme.textTertiary.opacity(index < flow.stepIndex ? 0.7 : 0.35))
                    .frame(width: index == flow.stepIndex ? 16 : 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(flow.stepIndex + 1) of \(flow.steps.count)")
    }

    private var secondary: String? {
        switch flow.step {
        case .welcome, .ready: nil
        case .status: "Not now"
        default: "Skip"
        }
    }

    private var primaryTitle: String {
        switch flow.step {
        case .welcome: "Get started"
        case .agent: flow.agent.map { "Use \($0.displayName)" } ?? "Continue"
        case .projects:
            switch flow.pickedFolders.count {
            case 0: "Continue"
            case 1: "Add 1 project"
            case let n: "Add \(n) projects"
            }
        case .face: flow.face == .chat ? "Use Chat" : "Use Terminal"
        case .status: "Turn on"
        case .ready:
            flow.pickedFolders.first.map { "Open \(($0 as NSString).lastPathComponent)" } ?? "Start"
        }
    }
}
