import SwiftUI

/// Settings → Island.
struct IslandSettingsView: View {
    @Bindable private var island = Island.shared

    var body: some View {
        Form {
            Section {
                Toggle("Show the island", isOn: $island.settings.isOn)
                Text("It sits around the camera at the top of your screen and shows what's playing, what Claude is doing and your next meeting. Point at it to open it.")
                    .font(.caption).foregroundStyle(.secondary)
                if island.isSteppingAside {
                    Label("Hidden while the installed AgentX shows its own island.", systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
                if let other = island.otherIsland {
                    Label("\(other) is running. If it shows an island too, turn that one off so they don't cover each other.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Group {
                Section("Pages") {
                    ForEach(island.settings.pages) { page in
                        HStack {
                            Label { Text(page.title) } icon: { Image(systemName: page.symbol).frame(width: 20) }
                            Spacer()
                            Group {
                                Button("Move Up", systemImage: "chevron.up") { move(page, by: -1) }.disabled(island.settings.pages.first == page).help("Move Up")
                                Button("Move Down", systemImage: "chevron.down") { move(page, by: 1) }.disabled(island.settings.pages.last == page).help("Move Down")
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            Toggle(page.title, isOn: shows(page)).labelsHidden()
                                .disabled(island.settings.shownPages == [page])   // one always stays
                        }
                    }
                    Picker("It opens on", selection: $island.settings.opensOnWhatsUp) {
                        Text("What's going on").tag(true)
                        Text("The page you used last").tag(false)
                    }
                }
                Section("Opening") {
                    Picker("Open it by", selection: $island.settings.opensOnHover) {
                        Text("Pointing at it").tag(true)
                        Text("Clicking it").tag(false)
                    }
                    if island.settings.opensOnHover {
                        LabeledContent("Wait before opening") {
                            HStack {
                                Slider(value: $island.settings.hoverDelay, in: 0...0.8, step: 0.08).frame(width: 180)
                                Text(island.settings.hoverDelay == 0 ? "None" : "\(island.settings.hoverDelay.formatted(.number.precision(.fractionLength(2)))) s")
                                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                            }
                        }
                    }
                    Picker("When you move away, keep open", selection: $island.settings.stays) {
                        Text("Nothing").tag(IslandSettings.Stays.never)
                        Text("The file shelf, for a while").tag(IslandSettings.Stays.shelf)
                        Text("Any page, until you close it").tag(IslandSettings.Stays.every)
                    }
                    Text("This is for a page whose button you clicked. The shelf waits \(Int(Island.shelfWaits)) seconds, so you can fetch a file. To close a page yourself, click its button again or the arrow at the bottom.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("While it's closed") {
                    Toggle("Show music that's playing", isOn: $island.settings.showsMusicWhenClosed)
                    Toggle("Show Claude working", isOn: $island.settings.showsClaudeWhenClosed)
                    Toggle("Show how many files are on the shelf", isOn: $island.settings.showsFilesWhenClosed)
                    Picker("Count down to a meeting", selection: $island.settings.meetingLead) {
                        ForEach([5, 10, 15, 30, 60], id: \.self) { Text("From \($0) minutes before").tag($0) }
                        Divider()
                        Text("Never").tag(0)
                    }
                    Toggle("Show several of these at once", isOn: $island.settings.showsBubbles)
                    Text("What comes first is beside the camera, and each of the others gets a round bubble next to it. Point at a bubble to open it.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Grow for a moment when Claude finishes or needs you", isOn: $island.settings.speaksUp)
                    Toggle("Grow for a moment when a meeting is about to start", isOn: $island.settings.announcesMeetings)
                }
                Section("Volume and brightness keys") {
                    Toggle("Show the level in the island", isOn: $island.settings.showsLevels)
                    Text("It shows beside the camera while you press the keys, and macOS's own bubble stays away.")
                        .font(.caption).foregroundStyle(.secondary)
                    if island.needsAccessibility {
                        LabeledContent {
                            Button("Allow…") {
                                AXReader.requestTrust()
                                AXReader.openSettings()
                            }
                        } label: {
                            Label("AgentX needs Accessibility to catch these keys. It never gets what you type.", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                Section("Claude") {
                    Toggle("Answer Claude in the island", isOn: $island.settings.answersHere)
                    Text("What Claude finished and what it asks stays on its page until you answer or dismiss it. Type or speak your answer. Sessions in other apps are answered there.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Files") {
                    Picker("After you drag a file out", selection: $island.settings.clearsAfterDragging) {
                        Text("Take it off the shelf").tag(true)
                        Text("Keep it there").tag(false)
                    }
                    Text("The shelf remembers where files are: they stay in their folder. Dragging one to a folder on the same disk moves it, as in Finder. Hold ⌥ to copy.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Look") {
                    Picker("Style", selection: $island.settings.style) {
                        Text("Glow").tag(IslandSettings.Style.glow)
                        Text("Black").tag(IslandSettings.Style.black)
                        Text("Glass").tag(IslandSettings.Style.glass)
                    }
                    Text("The panel in the menu bar has the same style and the same light.")
                        .font(.caption).foregroundStyle(.secondary)
                    if island.settings.style != .black {
                        Toggle("A faint light around it while it's closed", isOn: $island.settings.glowsWhenClosed)
                    }
                    Picker("Size", selection: $island.settings.size) {
                        ForEach(IslandSettings.Size.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Picker("Display", selection: $island.settings.display) {
                        Text("The MacBook's own").tag(IslandSettings.Display.builtIn)
                        Text("The one with the menu bar").tag(IslandSettings.Display.main)
                    }
                    Toggle("Show over full-screen apps", isOn: $island.settings.showsInFullScreen)
                    if island.geometry.hasNotch {
                        fit("Height", $island.settings.extraHeight, -4...12)
                        fit("Width", $island.settings.extraWidth, -8...24)
                        Text("macOS gives the camera's size only roughly. While you drag, the island turns orange: stop when a thin, even line shows around the camera.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Sound and Display") {
                    ForEach(IslandSettings.Control.allCases, id: \.self) { Toggle($0.title, isOn: shows($0)) }
                    Text("To change one app's volume or output, macOS asks once to let AgentX record system audio. AgentX only passes the sound on: nothing is recorded or kept.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Button("Reset to Defaults") { island.settings = IslandSettings() }.disabled(island.settings == IslandSettings())
                }
            }
            .disabled(!island.settings.isOn)
        }
        .formStyle(.grouped)
    }

    /// Fits the island to the camera, showing it while you drag.
    private func fit(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        LabeledContent("\(title) around the camera") {
            HStack {
                Slider(value: value, in: range, step: 1) { Text(title) } onEditingChanged: { island.isFitting = $0 }
                    .labelsHidden().frame(width: 180)
                Text("\(value.wrappedValue > 0 ? "+" : "")\(Int(value.wrappedValue)) pt")
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            }
        }
    }

    private func move(_ page: IslandPage, by step: Int) {
        guard let from = island.settings.pages.firstIndex(of: page), island.settings.pages.indices.contains(from + step) else { return }
        withAnimation(Motion.arrive) { island.settings.pages.swapAt(from, from + step) }
    }

    private func shows(_ page: IslandPage) -> Binding<Bool> {
        Binding(get: { !island.settings.hiddenPages.contains(page) },
                set: { if $0 { island.settings.hiddenPages.remove(page) } else { island.settings.hiddenPages.insert(page) } })
    }

    private func shows(_ control: IslandSettings.Control) -> Binding<Bool> {
        Binding(get: { island.settings.shows(control) },
                set: { if $0 { island.settings.hiddenControls.remove(control) } else { island.settings.hiddenControls.insert(control) } })
    }
}

extension IslandSettings.Control {
    var title: String {
        switch self {
        case .brightness: "Display brightness"
        case .keyboard: "Keyboard brightness"
        case .volume: "Volume"
        case .outputs: "Where sound plays"
        case .apps: "Each app's volume and output"
        }
    }
}
