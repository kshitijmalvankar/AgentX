import SwiftUI

/// Brightness, the keyboard's light, the volume, and each app's own volume and output.
struct ControlsPage: View {
    let island: Island
    @State private var appsHeight: CGFloat = 40
    private var settings: IslandSettings { island.settings }
    private var controls: SystemControls { island.controls }
    private var sound: SoundMixer { island.sound }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsBrightness || showsKeyboard {
                HStack(spacing: 12) {
                    if showsBrightness, let level = controls.brightness {
                        IslandSlider(label: "Display brightness", symbol: "sun.max.fill", value: level) { controls.setBrightness($0) }
                    }
                    if showsKeyboard, let level = controls.keyboard {
                        IslandSlider(label: "Keyboard brightness", symbol: "light.max", value: level) { controls.setKeyboard($0) }
                    }
                }
            }
            if settings.shows(.volume) {
                if let volume = sound.volume {
                    IslandSlider(label: "Volume", symbol: volumeSymbol(volume), value: sound.isMuted ? 0 : Double(volume),
                                 symbolAction: { sound.setMuted(!sound.isMuted) }) { sound.setVolume(Float($0)) }
                } else if let output = sound.output {
                    Note(symbol: "speaker.wave.2.fill", text: "\(output.name) has its own volume buttons.")
                }
            }
            if settings.shows(.outputs), !sound.outputs.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(sound.outputs) { output in
                            OutputChip(output: output, isOn: output.id == sound.output?.id) { sound.use(output) }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            if settings.shows(.apps) { apps }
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

    @ViewBuilder private var apps: some View {
        if sound.apps.isEmpty {
            Text("Apps show up here when they play something.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                .padding(.top, 2)
        } else {
            ScrollView {
                VStack(spacing: 8) { ForEach(sound.apps) { AppRow(app: $0, sound: sound) } }
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { appsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(appsHeight, 210))
        }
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
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(.orange) }
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.65))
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
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 29)
                .foregroundStyle(isOn ? .black : .white)
                .background(.white.opacity(isOn ? 0.92 : isHovered ? 0.2 : 0.11), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help("Play this Mac's sound on \(output.name)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct AppRow: View {
    let app: SoundMixer.App
    let sound: SoundMixer

    var body: some View {
        let choice = sound.choice(for: app)
        HStack(spacing: 10) {
            Group {
                if let icon = AppIcons.icon(app.id) { Image(nsImage: icon).resizable() } else { Image(systemName: "app.fill").resizable() }
            }
            .frame(width: 24, height: 24)
            .opacity(app.isPlaying ? 1 : 0.5)
            Text(app.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).frame(width: 96, alignment: .leading)
                .foregroundStyle(.white.opacity(app.isPlaying ? 1 : 0.6))
            IslandSlider(label: "\(app.name) volume", symbol: choice.isMuted || choice.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                         value: choice.isMuted ? 0 : Double(choice.volume), height: 24,
                         symbolAction: { change { $0.isMuted.toggle() } }) { level in
                change { ($0.volume, $0.isMuted) = (Float(level), false) }
            }
            OutputMenu(sound: sound, app: app)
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
    let sound: SoundMixer
    let app: SoundMixer.App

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
            Image(systemName: sound.output(for: app)?.symbol ?? "speaker.wave.2.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(own == nil ? .white.opacity(0.7) : .black)
                .frame(width: 34, height: 24)
                .background(.white.opacity(own == nil ? 0.11 : 0.92), in: .capsule)
                .contentShape(.capsule)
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
