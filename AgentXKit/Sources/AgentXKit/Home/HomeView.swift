import SwiftUI

/// The home screen: AgentX's six sections as bubbles that float in the window. A bubble
/// shows its name, and how things are going while something is; click it and it opens
/// into its page.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var isActive

    let frames: [AppSection: CGRect]
    let views: FloatingViews
    /// Nothing is open on top of it.
    let isShowing: Bool

    @State private var hasArrived = false

    var body: some View {
        let statuses = Dictionary(uniqueKeysWithValues: AppSection.allCases.map { ($0, model.bubbleStatus(of: $0)) })
        ZStack(alignment: .topLeading) {
            HomeBackdrop(frames: frames).ignoresSafeArea()
            Greeting()
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
                .arrives()
            bubbles(statuses)
            EngineStatusLine()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 16)
            if isShowing { HomeToolbar() }
        }
        .onAppear { hasArrived = true }
        .task(id: isShowing) { await watch() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if isShowing { model.github.refreshIfStale() }
        }
    }

    /// Room around each bubble for its shadow and ring.
    private static let margin: CGFloat = 44

    private func bubbles(_ statuses: [AppSection: BubbleStatus]) -> some View {
        ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { index, section in
            if let frame = frames[section], let status = statuses[section] {
                // They rest while you can't see them, or are working in another app.
                Floating(section: section, isFloating: isShowing && isActive && !reduceMotion, margin: Self.margin, views: views,
                         content: bubble(section, status, diameter: frame.width).modifier(PopsIn(order: index, hasArrived: hasArrived)))
                    .frame(width: frame.width + Self.margin * 2, height: frame.height + Self.margin * 2)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
    }

    private func bubble(_ section: AppSection, _ status: BubbleStatus, diameter: CGFloat) -> some View {
        Button { model.section = section } label: {
            BubbleFace(section: section, status: status, diameter: diameter)
        }
        .buttonStyle(BubbleButtonStyle(tint: section.tint))
        .overlay {
            if let color = status.color {
                ActivityRing(style: status.ring, color: color).padding(-6).transition(.opacity)
            }
        }
        .animation(Motion.arrive, value: status.tone)
        .frame(width: diameter, height: diameter)
        .padding(Self.margin)
        .accessibilityLabel([section.title, status.text].compactMap { $0 }.joined(separator: ", "))
    }

    /// Keep what the bubbles show fresh while they're showing.
    private func watch() async {
        guard isShowing else { return }
        model.github.refreshIfStale()
        model.system.beginWatching()
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        // The System page may be opening: let it take over, so its charts keep their history.
        Task {
            try? await Task.sleep(for: .seconds(2))
            model.system.endWatching()
        }
    }
}

extension AppSection {
    /// The section's own colour: its bubble, and the light around it.
    var tint: Color {
        switch self {
        case .sessions: .blue
        case .chats: Color(red: 0.88, green: 0.49, blue: 0.34)
        case .github: .purple
        case .system: .green
        case .dashboard: .pink
        case .automations: .teal
        }
    }
}

// MARK: A bubble

/// What's inside a bubble: its symbol, its name, and a line while something is going on.
struct BubbleFace: View {
    let section: AppSection
    let status: BubbleStatus
    let diameter: CGFloat

    var body: some View {
        VStack(spacing: diameter * 0.055) {
            Image(systemName: section.symbol)
                .font(.system(size: diameter * 0.2, weight: .medium))
                .foregroundStyle(section.tint.gradient)
                .frame(height: diameter * 0.24)
            Text(section.title)
                .font(.system(size: max(13, diameter * 0.092), weight: .semibold, design: .rounded))
            if let text = status.text {
                Text(text)
                    .font(.system(size: max(11, diameter * 0.066), weight: .medium, design: .rounded))
                    .foregroundStyle(status.color ?? .secondary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: diameter * 0.74)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(width: diameter, height: diameter)
        .contentShape(.circle)
        .animation(Motion.arrive, value: status)
    }
}

extension BubbleStatus {
    /// nil: nothing to point out.
    var color: Color? {
        switch tone {
        case .quiet: nil
        case .working: .blue
        case .needsYou: .orange
        case .warning: .red
        }
    }

    var ring: ActivityRing.Style {
        if let progress { return .progress(progress) }
        return switch tone {
        case .working: .turning
        case .needsYou: .glowing
        case .quiet, .warning: .steady
        }
    }
}

/// Glass that swells under the pointer and gives a little when you press it.
private struct BubbleButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View { Glass(configuration: configuration, tint: tint) }

    private struct Glass: View {
        let configuration: Configuration
        let tint: Color
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .glassEffect(.regular.tint(tint.opacity(hovering ? 0.22 : 0.12)).interactive(), in: .circle)
                // The light a soap bubble catches along its edge.
                .overlay {
                    Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.05), tint.opacity(0.35)],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                }
                .shadow(color: tint.opacity(hovering ? 0.35 : 0.18), radius: hovering ? 26 : 16, y: 10)
                .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.95 : hovering ? 1.06 : 1)
                .animation(.spring(duration: 0.35, bounce: 0.35), value: hovering)
                .animation(.spring(duration: 0.2, bounce: 0.2), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

/// The bubbles pop up one after another the first time.
private struct PopsIn: ViewModifier {
    let order: Int
    let hasArrived: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(hasArrived || reduceMotion ? 1 : 0.3)
            .opacity(hasArrived ? 1 : 0)
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.6, bounce: 0.35).delay(0.05 + Double(order) * 0.06), value: hasArrived)
    }
}

// MARK: Around the bubbles

/// Soft light in each section's colour behind its bubble, for the glass to pick up.
private struct HomeBackdrop: View {
    let frames: [AppSection: CGRect]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { window in
            // The frames start below the toolbar; this starts at the window's top.
            let top = window.safeAreaInsets.top
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .windowBackgroundColor)))
                for section in AppSection.allCases {
                    guard let frame = frames[section] else { continue }
                    context.glow(section.tint, at: CGPoint(x: frame.midX, y: frame.midY + top), radius: frame.width * 1.35,
                                 strength: SectionLight.strength(colorScheme))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The light of a page: its bubble's colour, falling in from the top, with a little of it
/// in the opposite corner. It stands still, so it costs nothing while you read.
struct PageBackdrop: View {
    let section: AppSection
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .windowBackgroundColor)))
            for light in SectionLight.page(size) {
                context.glow(section.tint, at: light.center, radius: light.radius, strength: SectionLight.strength(colorScheme) * light.share)
            }
        }
        .accessibilityHidden(true)
    }
}

/// How the sections' colours shine, the same on the home screen and on their pages.
enum SectionLight {
    struct Spot: Equatable { var center: CGPoint, radius: CGFloat, share: Double }

    static func strength(_ scheme: ColorScheme) -> Double { scheme == .dark ? 0.3 : 0.24 }

    /// Where the light falls on a page of this size.
    static func page(_ size: CGSize) -> [Spot] {
        let reach = max(size.width, size.height)
        return [Spot(center: CGPoint(x: size.width * 0.28, y: 0), radius: reach * 0.7, share: 1),
                Spot(center: CGPoint(x: size.width, y: size.height), radius: reach * 0.5, share: 0.6)]
    }
}

private extension GraphicsContext {
    func glow(_ color: Color, at center: CGPoint, radius: CGFloat, strength: Double) {
        fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
             with: .radialGradient(Gradient(colors: [color.opacity(strength), color.opacity(0)]), center: center, startRadius: 0, endRadius: radius))
    }
}

/// The date and "Good morning".
private struct Greeting: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 3) {
            Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(greeting).font(.system(size: 28, weight: .bold, design: .rounded))
        }
        .accessibilityElement(children: .combine)
    }

    private var greeting: String {
        let name = model.github.snapshot?.profile.name?.split(separator: " ").first.map(String.init)
        let hello = switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
        return name.map { "\(hello), \($0)" } ?? hello
    }
}

/// Your plan, and whether Claude's engine is running.
private struct EngineStatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var label: String {
        switch model.client.status {
        case .ready: model.account?.account.planLabel ?? "Engine ready"
        case .starting: "Starting engine…"
        case .stopped: "Engine stopped"
        case .failed: "Engine error"
        }
    }

    private var color: Color {
        switch model.client.status {
        case .ready: model.account?.account.isSignedIn == false ? .orange : .green
        case .starting: .yellow
        case .stopped, .failed: .red
        }
    }
}

/// The home screen's title and buttons, there only while it's showing.
private struct HomeToolbar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .navigationTitle(AppChannel.current.displayName)
            .toolbar {
                ToolbarSpacer(.flexible)   // no title to push them to the right
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("New Chat", systemImage: "square.and.pencil") { model.newChat() }
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                        .help("New chat (⇧⌘N)")
                    Button("New Session", systemImage: "plus") { model.showNewSession = true }
                        .help("New coding session (⌘N)")
                }
            }
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}
