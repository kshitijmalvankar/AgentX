import SwiftUI

/// The island: black around the camera, growing into what it has to say.
struct IslandView: View {
    let island: Island
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var space

    private var geometry: IslandGeometry { island.geometry }
    private var isOpen: Bool { island.phase == .open }

    static func noticeSize(_ geometry: IslandGeometry) -> CGSize {
        CGSize(width: max(360, geometry.notch.width + 150), height: geometry.notch.height + 54)
    }

    private var size: CGSize {
        switch island.phase {
        case .closed: geometry.closedSize(isBusy: island.glance != nil)
        case .notice: Self.noticeSize(geometry)
        case .open: CGSize(width: island.settings.size.width, height: island.openHeight)
        }
    }

    private var shape: IslandShape {
        switch island.phase {
        case .closed: IslandShape(top: 5, bottom: 10)
        case .notice: IslandShape(top: 8, bottom: 24)
        case .open: IslandShape(top: 12, bottom: 30)
        }
    }

    /// With nothing to say, the camera is the island. What's left is just enough for macOS to give it
    /// clicks, which it doesn't for a window's empty parts.
    private var isInvisible: Bool { island.phase == .closed && island.glance == nil && !island.isFitting }

    private var motion: Animation {
        if reduceMotion { return .easeOut(duration: 0.15) }
        return island.phase == .closed ? .spring(duration: 0.32, bounce: 0) : .spring(duration: 0.4, bounce: 0.16)
    }

    var body: some View {
        ZStack(alignment: .top) {
            background.opacity(isInvisible ? 0.01 : 1)
            // Cut to the outline as it grows and shrinks, also what's on its way out.
            ZStack(alignment: .top) { content }
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(shape)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .animation(motion, value: island.phase)
        .animation(motion, value: isInvisible)
        .animation(motion, value: island.glance)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0), value: island.openHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .tint(.white)
    }

    @ViewBuilder private var background: some View {
        // Black while it's small, whatever you chose: it's one with the camera then.
        if island.isFitting, island.phase == .closed {
            shape.fill(.orange)   // to see it next to the camera
        } else if island.settings.look == .glass, isOpen {
            Color.clear.glassEffect(.regular.tint(.black.opacity(0.6)), in: shape)
                .transition(.opacity)
        } else {
            shape.fill(.black)
                .shadow(color: .black.opacity(island.phase == .closed ? 0 : 0.45), radius: 18, y: 8)
        }
    }

    @ViewBuilder private var content: some View {
        switch island.phase {
        case .closed:
            ClosedIsland(island: island)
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
            .accessibilityLabel(label(glance))
        } else {
            Color.clear
        }
    }

    @ViewBuilder private func left(_ side: IslandGlance.Left) -> some View {
        switch side {
        case .cover: CoverArt(playing: island.nowPlaying, size: 22, radius: 6)
        case .claude: Image(systemName: "sparkle").font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange.gradient)
        case .meeting: Image(systemName: "calendar").font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan)
        case .files: Image(systemName: "tray.full.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
        case .hand: Image(systemName: "hand.raised.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
        }
    }

    @ViewBuilder private func right(_ side: IslandGlance.Right) -> some View {
        switch side {
        case .bars: SoundBars(color: island.nowPlaying.tint).frame(width: 17, height: 14)
        case .working(let progress):
            ActivityRing(style: progress.map { .progress($0) } ?? .turning, color: .orange, lineWidth: 2.5).frame(width: 16, height: 16)
        case .count(let count):
            Text("\(count)").font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(.orange)
        case .minutes(let minutes):
            Text(minutes == 0 ? "Now" : "\(minutes)m").font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText()).foregroundStyle(.cyan)
        case .files(let count):
            Text("\(count)").font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.75))
        }
    }

    private func label(_ glance: IslandGlance) -> String {
        switch glance.right {
        case .bars: "Playing \(island.nowPlaying.track?.title ?? "")"
        case .working: "Claude is working"
        case .count(let count): count == 1 ? "Claude needs you" : "\(count) things need you"
        case .minutes(let minutes): "\(island.meetings.soon?.title ?? "Your meeting") \(minutes == 0 ? "starts now" : "in \(minutes) minutes")"
        case .files(let count): count == 1 ? "1 file on the shelf" : "\(count) files on the shelf"
        }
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
        HStack(spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.bounce, options: .nonRepeating, value: notice.id)
            VStack(alignment: .leading, spacing: 1) {
                Text(notice.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(notice.detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let meeting = notice.meeting, let call = meeting.call { JoinButton(call: call) { join(meeting) } }
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 14)
        .foregroundStyle(.white)
        .accessibilityElement(children: notice.meeting == nil ? .combine : .contain)
        .accessibilityAddTraits(.isButton)
    }

    private var symbol: String {
        switch notice.kind {
        case .needsYou: "hand.raised.fill"
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .meeting: "calendar"
        }
    }

    private var tint: Color {
        switch notice.kind {
        case .needsYou: .orange
        case .done: .green
        case .failed: .red
        case .meeting: .cyan
        }
    }
}

// MARK: Open

private struct OpenIsland: View {
    let island: Island
    @Environment(\.openSettings) private var openSettings
    @Environment(AppModel.self) private var model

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
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 20)
        }
        .foregroundStyle(.white)
    }

    private func pageButton(_ page: IslandPage) -> some View {
        BarButton(symbol: page.symbol, label: page.title, isOn: island.page == page, badge: badge(page)) {
            withAnimation(Motion.quick) { island.page = page }
        }
    }

    private func badge(_ page: IslandPage) -> Bool {
        switch page {
        case .claude: !model.sessions.approvals.isEmpty
        case .calendar: island.meetings.soon != nil
        case .nowPlaying, .shelf, .controls: false
        }
    }
}

/// A small round button beside the camera.
private struct BarButton: View {
    let symbol: String
    let label: String
    var isOn = false
    var badge = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 32, height: 24)
                .background(.white.opacity(isOn ? 0.18 : isHovered ? 0.1 : 0), in: .capsule)
                .foregroundStyle(.white.opacity(isOn || isHovered ? 1 : 0.55))
                .overlay(alignment: .topTrailing) {
                    if badge { Circle().fill(.orange).frame(width: 7, height: 7).offset(x: -4, y: 2) }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A slider like Control Center's: a filled capsule with its symbol inside.
struct IslandSlider: View {
    let label: String
    let symbol: String
    let value: Double
    var tint = Color.white
    var height: CGFloat = 30
    /// A click on the symbol (mute).
    var symbolAction: (() -> Void)?
    let changed: (Double) -> Void
    @State private var dragged: Double?

    var body: some View {
        GeometryReader { area in
            let shown = dragged ?? value
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.13))
                Capsule().fill(tint.opacity(0.92))
                    .frame(width: height + (area.size.width - height) * min(1, max(0, shown)))
                Image(systemName: symbol)
                    .font(.system(size: height * 0.42, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.7))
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
