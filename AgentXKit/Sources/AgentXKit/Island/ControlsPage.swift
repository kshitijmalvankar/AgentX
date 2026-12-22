import SwiftUI

/// Brightness, the keyboard's light, the volume, and each app's own volume and output.
struct ControlsPage: View {
    let island: Island
    private var settings: IslandSettings { island.settings }
    private var controls: SystemControls { island.controls }
    private var sound: SoundMixer { island.sound }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if showsVolume || showsBrightness || showsKeyboard {
                HStack(spacing: 12) {
                    if showsVolume, let volume = sound.volume {
                        IslandSlider(label: "Volume", symbol: volumeSymbol(volume), value: sound.isMuted ? 0 : Double(volume),
                                     symbolAction: { sound.setMuted(!sound.isMuted) }) { sound.setVolume(Float($0)) }
                    }
                    if showsBrightness, let level = controls.brightness {
                        IslandSlider(label: "Display brightness", symbol: "sun.max.fill", value: level) { controls.setBrightness($0) }
                    }
                    if showsKeyboard, let level = controls.keyboard {
                        IslandSlider(label: "Keyboard brightness", symbol: "light.max", value: level) { controls.setKeyboard($0) }
                    }
                }
            }
            if settings.shows(.volume), sound.volume == nil, let output = sound.output {
                Note(symbol: "speaker.wave.2.fill", text: "\(output.name) has its own volume buttons.")
            }
            // One or two outputs fit beside the apps; more get a row of their own.
            let fits = showsOutputs && settings.shows(.apps) && sound.outputs.count < 3
            if showsOutputs, !fits {
                ScrollView(.horizontal) { HStack(spacing: 8) { chips } }.scrollIndicators(.never)
            }
            if settings.shows(.apps) {
                HStack(spacing: 16) {
                    apps.frame(maxWidth: .infinity, alignment: .leading)
                    if fits { VStack(alignment: .trailing, spacing: 7) { chips }.frame(maxWidth: 200, alignment: .trailing).fixedSize() }
                }
                notes
            }
        }
        .task {
            sound.refreshApps()
            // They also change with their keys, and by themselves: keep up while it's open.
            while !Task.isCancelled {
                controls.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var showsBrightness: Bool { settings.shows(.brightness) && controls.brightness != nil }
    private var showsKeyboard: Bool { settings.shows(.keyboard) && controls.keyboard != nil }

    private var showsVolume: Bool { settings.shows(.volume) && sound.volume != nil }
    private var showsOutputs: Bool { settings.shows(.outputs) && !sound.outputs.isEmpty }

    private var chips: some View {
        ForEach(sound.outputs) { output in
            OutputChip(output: output, isOn: output.id == sound.output?.id) { sound.use(output) }
        }
    }

    @ViewBuilder private var apps: some View {
        if sound.apps.isEmpty {
            Text("Apps show up here when they play something.").font(.system(size: 13)).foregroundStyle(.white.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 6) { ForEach(sound.apps) { AppDial(app: $0, sound: sound) } }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder private var notes: some View {
        if sound.access == .denied {
            HStack {
                Note(symbol: "lock.fill", text: "To change an app's sound, allow AgentX under System Audio Recording Only.")
                IslandButton("Open Settings", symbol: "gearshape") {
                    island.close()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") { NSWorkspace.shared.open(url) }
                }
            }
        }
        if let other = sound.otherMixer { Note(symbol: "exclamationmark.triangle.fill", text: "\(other) can change apps' sound too. Do it in only one of them, or sound can double.") }
        if let problem = sound.problem { Note(symbol: "exclamationmark.triangle.fill", text: problem) }
    }

    private func volumeSymbol(_ volume: Float) -> String {
        if sound.isMuted || volume == 0 { return "speaker.slash.fill" }
        return volume < 0.34 ? "speaker.wave.1.fill" : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

private struct Note: View {
    let symbol: String
    let text: String

    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(IslandLight.claude.first) }
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.7))
    }
}

private struct OutputChip: View {
    let output: SoundMixer.Output
    let isOn: Bool
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            Label(output.name, systemImage: output.symbol)
                .font(.system(size: 12.5, weight: isOn ? .semibold : .medium))
                .symbolRenderingMode(.monochrome)
                .lineLimit(1)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .foregroundStyle(isOn ? .black : .white)
                .background(.white.opacity(isOn ? 1 : 0), in: .capsule)
                .frosted(.capsule, isBright: isHovered)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help("Play this Mac's sound on \(output.name)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// An app's sound: the ring around it is its volume. Drag to turn it, click to mute.
struct AppDial: View {
    let app: SoundMixer.App
    let sound: SoundMixer
    @State private var isHovered = false
    /// The volume when the drag began.
    @State private var start: Double?
    @State private var hasMoved = false

    /// How far you drag from silent to full.
    static let travel: CGFloat = 130

    /// Up and to the right is louder.
    static func volume(from start: Double, dragged: CGSize) -> Double {
        min(1, max(0, start + (dragged.width - dragged.height) / travel))
    }

    var body: some View {
        let choice = sound.choice(for: app), level = choice.isMuted ? 0 : Double(choice.volume)
        VStack(spacing: 7) {
            ZStack {
                Circle().stroke(.white.opacity(isHovered || start != nil ? 0.24 : 0.14), lineWidth: 4)
                Circle().trim(from: 0, to: level)
                    .stroke(AngularGradient(colors: [IslandLight.sound.first, IslandLight.sound.second], center: .center, startAngle: .zero, endAngle: .degrees(360 * max(0.05, level))),
                            style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Group {
                    if let icon = AppIcons.icon(app.id) { Image(nsImage: icon).resizable() } else { Image(systemName: "app.fill").resizable() }
                }
                .frame(width: 38, height: 38)
                .opacity(level == 0 ? 0.35 : app.isPlaying ? 1 : 0.6)
                if level == 0 { Image(systemName: "speaker.slash.fill").font(.system(size: 15, weight: .semibold)) }
            }
            .frame(width: 60, height: 60)
            .contentShape(.circle)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                if !hasMoved, hypot(drag.translation.width, drag.translation.height) < 3 { return }
                hasMoved = true
                let from = start ?? level
                start = from
                change { ($0.volume, $0.isMuted) = (Float(Self.volume(from: from, dragged: drag.translation)), false) }
            }.onEnded { _ in
                if !hasMoved { change { $0.isMuted.toggle() } }
                (start, hasMoved) = (nil, false)
            })
            .overlay(alignment: .bottomTrailing) {
                if sound.outputs.count > 1 { OutputMenu(sound: sound, app: app, look: .badge).offset(x: 5, y: 3) }
            }
            // Its name makes way for the number while you're at it.
            Text(isHovered || start != nil ? (choice.isMuted ? "Muted" : Format.percent(level)) : app.name)
                .font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(.white.opacity(app.isPlaying ? 0.85 : 0.6))
        }
        .padding(.top, 2)
        .frame(width: 78)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help("\(app.name): drag up for louder, down for quieter. Click to mute.")
        .accessibilityElement(children: .contain)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { level }, set: { new in change { ($0.volume, $0.isMuted) = (Float(new), false) } }), in: 0...1) { Text("\(app.name) volume") }
        }
    }

    private func change(_ edit: (inout SoundMixer.Choice) -> Void) {
        var choice = sound.choice(for: app)
        edit(&choice)
        sound.set(choice, for: app)
    }
}

/// Where one app plays: like the Mac, or on an output of its own.
struct OutputMenu: View {
    /// With the output's name, only its symbol, or small on the app's ring.
    enum Look { case named, symbol, badge }
    let sound: SoundMixer
    let app: SoundMixer.App
    let look: Look

    var body: some View {
        let own = sound.choice(for: app).output
        Menu {
            Toggle("Same as this Mac", isOn: picks(nil))
            Divider()
            ForEach(sound.outputs) { output in
                Toggle(isOn: picks(output.id)) { Label(output.name, systemImage: output.symbol) }
            }
            if let own, !sound.outputs.contains(where: { $0.id == own }) {
                Divider()
                Text("Its own output isn't connected")
            }
        } label: {
            let output = sound.output(for: app), symbol = output?.symbol ?? "speaker.wave.2.fill"
            switch look {
            case .badge:
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(own == nil ? .white : .black)
                    .frame(width: 22, height: 22)
                    .background(own == nil ? Color(white: 0.26) : .white, in: .circle)
                    .overlay { Circle().strokeBorder(.black.opacity(0.5), lineWidth: 1) }
                    .contentShape(.circle)
            case .symbol, .named:
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                    if look == .named { Text(output?.name ?? "Output").lineLimit(1) }
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .frosted(.capsule)
                .contentShape(.capsule)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(app.name) plays on \(sound.output(for: app)?.name ?? "this Mac's output")")
        .accessibilityLabel("\(app.name) output")
    }

    private func picks(_ id: String?) -> Binding<Bool> {
        Binding(get: { sound.choice(for: app).output == id }, set: { _ in
            var choice = sound.choice(for: app)
            choice.output = id
            sound.set(choice, for: app)
        })
    }
}
