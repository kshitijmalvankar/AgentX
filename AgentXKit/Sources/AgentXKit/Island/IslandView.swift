import SwiftUI

/// The island: black around the camera, growing into what it has to say, lit by it from below.
struct IslandView: View {
    let island: Island
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var geometry: IslandGeometry { island.geometry }
    private var isOpen: Bool { island.phase == .open }

    static func noticeSize(_ geometry: IslandGeometry) -> CGSize {
        CGSize(width: max(360, geometry.notch.width + 150), height: geometry.notch.height + 62)
    }

    private var size: CGSize {
        switch island.phase {
        case .closed: geometry.closedSize(isBusy: island.glance != nil, showsLevel: island.level != nil)
        case .notice: Self.noticeSize(geometry)
        case .open: CGSize(width: island.settings.size.width, height: island.openHeight)
        }
    }

    private var shape: IslandShape {
        switch island.phase {
        case .closed: IslandShape(top: 5, bottom: island.glance == nil && island.level == nil ? 10 : 13)
        case .notice: IslandShape(top: 8, bottom: 28)
        case .open: IslandShape(top: 12, bottom: 36)
        }
    }

    /// With nothing to say, the camera is the island. What's left is just enough for macOS to give it
    /// clicks, which it doesn't for a window's empty parts.
    private var isInvisible: Bool { island.phase == .closed && island.glance == nil && island.level == nil && !island.isFitting }

    private var motion: Animation {
        if reduceMotion { return .easeOut(duration: 0.15) }
        return island.phase == .closed ? .spring(duration: 0.32, bounce: 0) : .spring(duration: 0.4, bounce: 0.16)
    }

    var body: some View {
        ZStack(alignment: .top) {
            background.opacity(isInvisible ? 0.01 : 1)
            // Cut to the outline as it grows and shrinks, also what's on its way out.
            ZStack(alignment: .top) {
                content
                if let level = island.levelBesideCamera {
                    LevelRow(level: level, geometry: geometry)
                        .frame(height: geometry.notch.height)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(shape)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        // Behind it, so that they come out of it and go back in.
        .background(alignment: .topTrailing) {
            HStack(spacing: IslandGeometry.bubbleGap) {
                ForEach(island.bubbles, id: \.page) { activity in
                    ActivityBubble(island: island, activity: activity)
                        .onTapGesture { island.open(activity.page) }
                        .transition(reduceMotion ? .opacity : .offset(x: -geometry.bubbleSize - IslandGeometry.bubbleGap).combined(with: .scale(scale: 0.5)).combined(with: .opacity))
                }
            }
            .frame(height: geometry.notch.height)
            .fixedSize()
            .alignmentGuide(.trailing) { $0[.leading] - IslandGeometry.bubbleGap }
        }
        .animation(motion, value: island.phase)
        .animation(motion, value: island.bubbles)
        .animation(motion, value: isInvisible)
        .animation(motion, value: island.glance)
        .animation(motion, value: island.level != nil)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0), value: island.openHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .environment(\.isOnIsland, true)
        .tint(.white)
    }

    @ViewBuilder private var background: some View {
        // Black while it's small, whatever you chose: it's one with the camera then.
        if island.isFitting, island.phase == .closed {
            shape.fill(.orange)   // to see it next to the camera
        } else {
            let light = island.settings.style == .black ? nil : island.light, isClosed = island.phase == .closed
            ZStack {
                if island.settings.style == .glass, isOpen {
                    Color.clear.glassEffect(.regular.tint(.black.opacity(0.6)), in: shape)
                        .transition(.opacity)
                } else {
                    shape.fill(.black)
                        .shadow(color: .black.opacity(isClosed ? 0 : 0.4), radius: 14, y: 6)
                        .shadow(color: outerLight(light), radius: isClosed ? 6 : 24, y: isClosed ? 1 : 12)
                }
                // Always there, so that it grows with the outline instead of being ahead of it.
                IslandGlow(light: light ?? .claude)
                    .clipShape(shape)
                    .opacity(isClosed || light == nil ? 0 : 1)
                shape.stroke(LinearGradient(colors: [.clear, .clear, .white.opacity(0.2)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    .opacity(isClosed ? 0 : 1)
            }
            .animation(.easeInOut(duration: 0.35), value: light)
        }
    }

    private func outerLight(_ light: IslandLight?) -> Color {
        guard let light else { return .clear }
        return island.phase == .closed ? light.first.opacity(island.settings.glowsWhenClosed ? 0.6 : 0) : light.first.opacity(0.32 * light.strength)
    }

    @ViewBuilder private var content: some View {
        switch island.phase {
        case .closed:
            ClosedIsland(island: island)
                .opacity(island.level == nil ? 1 : 0)
                .frame(height: geometry.notch.height)
                .contentShape(.rect)
                .onTapGesture { island.open() }
                .transition(.opacity)
        case .notice(let notice):
            NoticeView(notice: notice) { island.join($0) }
                .padding(.top, geometry.notch.height)
                .contentShape(.rect)
                .onTapGesture { island.follow(notice) }
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
        case .open:
            // Laid out at its final size at once; only the outline around it grows.
            OpenIsland(island: island)
                .frame(width: island.settings.size.width)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { island.openHeight = min($0, IslandGeometry.window.height - 40) }
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.06)), removal: .opacity.animation(.easeOut(duration: 0.1))))
        }
    }
}

// MARK: Closed

/// A small picture on each side of the camera.
private struct ClosedIsland: View {
    let island: Island

    var body: some View {
        if let glance = island.glance {
            HStack(spacing: 0) {
                left(glance.left).frame(width: IslandGeometry.wing)
                Spacer(minLength: 0)
                right(glance.right).frame(width: IslandGeometry.wing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(island.activities.first?.label(on: island) ?? "")
        } else {
            Color.clear
        }
    }

    @ViewBuilder private func left(_ side: IslandGlance.Left) -> some View {
        switch side {
        case .cover: CoverArt(playing: island.nowPlaying, size: 22, radius: 6)
        case .claude: symbol("sparkle", .claude)
        case .meeting: symbol("calendar", .calendar)
        case .files: symbol("tray.full.fill", .files)
        case .hand: symbol("hand.raised.fill", .claude)
        }
    }

    private func symbol(_ name: String, _ light: IslandLight) -> some View {
        Image(systemName: name).font(.system(size: 13, weight: .bold)).foregroundStyle(light.first)
    }

    private func number(_ text: String, _ light: IslandLight) -> some View {
        Text(text).font(.system(size: 12.5, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText()).foregroundStyle(light.first)
    }

    @ViewBuilder private func right(_ side: IslandGlance.Right) -> some View {
        switch side {
        case .bars: SoundBars(color: island.nowPlaying.light.first).frame(width: 17, height: 14)
        case .working(let progress):
            ActivityRing(style: progress.map { .progress($0) } ?? .turning, color: IslandLight.claude.first, lineWidth: 2.6).frame(width: 16, height: 16)
        case .count(let count): number("\(count)", .claude)
        case .minutes(let minutes): number(minutes == 0 ? "Now" : "\(minutes)m", .calendar)
        case .files(let count): number("\(count)", .files)
        }
    }
}

/// Something else that's going on, small and round.
private struct ActivityBubble: View {
    let island: Island
    let activity: IslandActivity

    var body: some View {
        let light = island.light(of: activity.page), size = island.geometry.bubbleSize
        picture(light)
            .frame(width: size, height: size)
            .background {
                Circle().fill(.black)
                    .shadow(color: light.first.opacity(island.settings.style != .black && island.settings.glowsWhenClosed ? 0.6 : 0), radius: 5, y: 1)
            }
            .contentShape(.circle)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(activity.label(on: island))
            .accessibilityAddTraits(.isButton)
            .help(activity.label(on: island))
    }

    @ViewBuilder private func picture(_ light: IslandLight) -> some View {
        switch activity {
        case .claude(let progress): ClaudeRing(progress: progress)
        case .music: CoverArt(playing: island.nowPlaying, size: 20, radius: 10)
        case .meeting(let minutes): Text(minutes == 0 ? "Now" : "\(minutes)m").font(.system(size: 10.5, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(light.first)
        case .files: Image(systemName: "tray.full.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(light.first)
        case .needsYou: Image(systemName: "hand.raised.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(light.first)
        }
    }
}

private extension IslandActivity {
    /// For VoiceOver, and when you rest the pointer on it.
    @MainActor func label(on island: Island) -> String {
        switch self {
        case .claude: "Claude is working"
        case .needsYou(let count): count == 1 ? "Claude needs you" : "\(count) things need you"
        case .music: "Playing \(island.nowPlaying.track?.title ?? "")"
        case .meeting(let minutes): "\(island.meetings.soon?.title ?? "Your meeting") \(minutes == 0 ? "starts now" : "in \(minutes) minutes")"
        case .files(let count): count == 1 ? "1 file on the shelf" : "\(count) files on the shelf"
        }
    }
}

/// Claude at work, where there's only room for one small thing.
private struct ClaudeRing: View {
    let progress: Double?

    var body: some View {
        ActivityRing(style: progress.map { .progress($0) } ?? .turning, color: IslandLight.claude.first, lineWidth: 2.2)
            .frame(width: 19, height: 19)
            .overlay { Image(systemName: "sparkle").font(.system(size: 8, weight: .bold)).foregroundStyle(IslandLight.claude.first) }
            .allowsHitTesting(false)
    }
}

/// Bars that dance while something plays. macOS moves them (Core Animation), so AgentX
/// has nothing to do meanwhile.
struct SoundBars: NSViewRepresentable {
    let color: Color
    var isMoving = true

    func makeNSView(context: Context) -> BarsView { BarsView() }
    func updateNSView(_ view: BarsView, context: Context) {
        view.show(color: NSColor(color), isMoving: isMoving && !context.environment.accessibilityReduceMotion)
    }

    final class BarsView: NSView {
        private let bars = (0..<4).map { _ in CALayer() }
        private var isMoving: Bool?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            bars.forEach { layer?.addSublayer($0) }
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(color: NSColor, isMoving moves: Bool) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bars.forEach { $0.backgroundColor = color.cgColor }
            CATransaction.commit()
            guard moves != isMoving else { return }
            isMoving = moves
            for (n, bar) in bars.enumerated() {
                bar.removeAllAnimations()
                bar.transform = CATransform3DMakeScale(1, 0.3, 1)
                guard moves else { continue }
                let animation = CAKeyframeAnimation(keyPath: "transform.scale.y")
                animation.values = [[0.35, 0.9, 0.5, 1, 0.35], [0.8, 0.4, 1, 0.55, 0.8], [0.5, 1, 0.35, 0.8, 0.5], [0.9, 0.5, 0.75, 0.3, 0.9]][n]
                animation.duration = [1.05, 0.9, 1.2, 1][n]
                animation.repeatCount = .infinity
                animation.isRemovedOnCompletion = false
                animation.calculationMode = .cubic
                bar.add(animation, forKey: "dance")
            }
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let width = bounds.width / CGFloat(bars.count * 2 - 1)
            for (n, bar) in bars.enumerated() {
                bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
                bar.position = CGPoint(x: width * (CGFloat(n) * 2 + 0.5), y: bounds.midY)
                bar.cornerRadius = width / 2
            }
            CATransaction.commit()
        }
    }
}

// MARK: Speaking up

private struct NoticeView: View {
    let notice: IslandNotice
    let join: (Meeting) -> Void

    var body: some View {
        HStack(spacing: 12) {
            LightMark(symbol: notice.kind.symbol, light: Island.light(of: notice.kind), size: 36)
                .symbolEffect(.bounce, options: .nonRepeating, value: notice.id)
            VStack(alignment: .leading, spacing: 1) {
                Text(notice.title).font(.system(size: 14.5, weight: .bold)).lineLimit(1)
                Text(notice.detail).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let meeting = notice.meeting, let call = meeting.call { JoinButton(call: call) { join(meeting) } }
        }
        .padding(.horizontal, 22)
        .padding(.top, 6)
        .padding(.bottom, 18)
        .foregroundStyle(.white)
        .accessibilityElement(children: notice.meeting == nil ? .combine : .contain)
        .accessibilityAddTraits(.isButton)
    }
}

private extension IslandNotice.Kind {
    var symbol: String {
        switch self {
        case .needsYou: "hand.raised.fill"
        case .done: "checkmark"
        case .failed: "exclamationmark"
        case .meeting: "calendar"
        }
    }
}

/// The same on one line, under the page you keep open.
private struct NoticeLine: View {
    let notice: IslandNotice
    let join: (Meeting) -> Void

    var body: some View {
        HStack(spacing: 9) {
            LightMark(symbol: notice.kind.symbol, light: Island.light(of: notice.kind), size: 24)
            Text(notice.title).font(.system(size: 13, weight: .bold)).lineLimit(1).layoutPriority(1)
            Text(notice.detail).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            Spacer(minLength: 0)
            if let meeting = notice.meeting, let call = meeting.call { JoinButton(call: call) { join(meeting) } }
        }
        .padding(.leading, 11)
        .padding(.trailing, notice.meeting?.call == nil ? 14 : 4)
        .frame(height: 46)
        .frosted(.capsule)
        .contentShape(.capsule)
        .accessibilityElement(children: notice.meeting == nil ? .combine : .contain)
        .accessibilityAddTraits(.isButton)
    }
}

/// A symbol on a round light: what this is about.
struct LightMark: View {
    let symbol: String
    let light: IslandLight
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(light.gradient, in: .circle)
            .shadow(color: light.first.opacity(0.5), radius: size * 0.2)
            .accessibilityHidden(true)
    }
}

// MARK: Open

private struct OpenIsland: View {
    let island: Island
    @Environment(\.openSettings) private var openSettings
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var space

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                let sides = island.geometry.buttonSides(island.settings.shownPages, width: island.settings.size.width)
                ForEach(sides.left, content: pageButton)
                Spacer(minLength: island.geometry.notch.width + 16)
                ForEach(sides.right, content: pageButton)
                BarButton(symbol: "macwindow", label: "Open AgentX") { island.leave { _ in } }
                BarButton(symbol: "gearshape.fill", label: "Island settings") {
                    island.close()
                    SettingsTab.open(.island)
                    NSApp.activate()
                    openSettings()
                }
            }
            .opacity(island.levelBesideCamera == nil ? 1 : 0)
            .padding(.horizontal, 14)
            .frame(height: max(30, island.geometry.notch.height))

            Group {
                switch island.page {
                case .nowPlaying: NowPlayingPage(island: island)
                case .claude: ClaudePage(island: island)
                case .calendar: CalendarPage(island: island)
                case .shelf: ShelfPage(island: island)
                case .controls: ControlsPage(island: island)
                }
            }
            .id(island.page)
            .transition(turn)
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .padding(.bottom, island.line == nil ? 24 : 14)

            if let line = island.line {
                NoticeLine(notice: line) { island.join($0) }
                    .onTapGesture { island.follow(line) }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 26)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) { if island.isKept { CloseHandle { island.close() }.transition(.opacity) } }
        .foregroundStyle(.white)
    }

    /// One page is gone before the next rises into its place, so their words never lie over each other.
    private var turn: AnyTransition {
        let arrives: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8))
        return .asymmetric(insertion: arrives.animation(.easeOut(duration: 0.22).delay(0.07)),
                           removal: .opacity.animation(.easeOut(duration: 0.07)))
    }

    private func pageButton(_ page: IslandPage) -> some View {
        let isHere = island.page == page
        return BarButton(symbol: page.symbol, label: isHere && island.isKept ? "Close \(page.title)" : page.title, light: isHere ? island.light(of: page).first : nil, space: space,
                         badge: badge(page), activity: isHere ? nil : activity(page)) {
            withAnimation(Motion.arrive) { island.pick(page) }
        }
    }

    /// What's going on there while you're on another page.
    private func activity(_ page: IslandPage) -> BarButton.Activity? {
        switch page {
        case .claude: model.claudeStatus.tone == .working ? .working(model.claudeStatus.progress) : nil
        case .nowPlaying: island.nowPlaying.track?.isPlaying == true ? .playing(island.nowPlaying.light.first) : nil
        case .calendar, .shelf, .controls: nil
        }
    }

    private func badge(_ page: IslandPage) -> Bool {
        switch page {
        case .claude: model.claudeStatus.tone == .needsYou || island.page != .claude && !island.shownFinished(model).isEmpty
        case .calendar: island.meetings.soon != nil
        case .nowPlaying, .shelf, .controls: false
        }
    }
}

/// Under a page that stays open: folds the island up.
private struct CloseHandle: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.compact.up")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(isHovered ? 1 : 0.45))
                .frame(width: 110, height: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help("Close the island")
        .accessibilityLabel("Close the island")
    }
}

/// A small button beside the camera. The page you're on is lit, with a dot under it.
private struct BarButton: View {
    /// Claude at work (how far, if that's known), or music in its colour.
    enum Activity: Equatable { case working(Double?), playing(Color) }

    let symbol: String
    let label: String
    /// Set for the page you're on.
    var light: Color?
    var space: Namespace.ID?
    var badge = false
    /// Shown instead of the symbol.
    var activity: Activity?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            picture
                .frame(width: 32, height: 26)
                .background(.white.opacity(isHovered && light == nil ? 0.1 : 0), in: .capsule)
                .overlay(alignment: .bottom) {
                    if let light, let space { Circle().fill(light).frame(width: 3.5, height: 3.5).offset(y: 1).matchedGeometryEffect(id: "dot", in: space) }
                }
                .overlay(alignment: .topTrailing) {
                    if badge { Circle().fill(IslandLight.claude.first).frame(width: 7, height: 7).offset(x: -4, y: 2) }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(activity.map { if case .working = $0 { "Working" } else { "Playing" } } ?? "")
        .accessibilityAddTraits(light == nil ? [] : .isSelected)
    }

    @ViewBuilder private var picture: some View {
        switch activity {
        case .working(let progress): ClaudeRing(progress: progress)
        case .playing(let color): SoundBars(color: color).frame(width: 15, height: 12)
        case nil:
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(light ?? .white.opacity(isHovered ? 1 : 0.5))
        }
    }
}

/// A slider like Control Center's: a filled capsule with its symbol inside, in the page's light.
struct IslandSlider: View {
    let label: String
    let symbol: String
    let value: Double
    var light = IslandLight.sound
    var height: CGFloat = 44
    /// A click on the symbol (mute).
    var symbolAction: (() -> Void)?
    let changed: (Double) -> Void
    @State private var dragged: Double?

    var body: some View {
        GeometryReader { area in
            let shown = dragged ?? value
            ZStack(alignment: .leading) {
                Color.clear.frosted(.capsule)
                Capsule().fill(LinearGradient(colors: [light.first, light.second], startPoint: .leading, endPoint: .trailing))
                    .frame(width: height + (area.size.width - height) * min(1, max(0, shown)))
                Image(systemName: symbol)
                    .font(.system(size: height * 0.36, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.white)
                    .frame(width: height, height: height)
                    .contentShape(.circle)
            }
            .contentShape(.capsule)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                // A plain click on the symbol isn't a move.
                if symbolAction != nil, drag.startLocation.x < height, abs(drag.translation.width) < 3 { return }
                let now = min(1, max(0, (drag.location.x - height / 2) / max(1, area.size.width - height)))
                dragged = now
                changed(now)
            }.onEnded { drag in
                if dragged == nil, drag.startLocation.x < height { symbolAction?() }
                dragged = nil
            })
        }
        .frame(height: height)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { changed($0) }), in: 0...1) { Text(label) }
        }
        .help(label)
    }
}
