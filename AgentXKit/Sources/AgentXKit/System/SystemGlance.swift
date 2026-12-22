import SwiftUI

/// The Mac's vitals in the menu bar's panel: four rings, the network, and the apps that use the most.
struct SystemGlance: View {
    let monitor: SystemMonitor
    let openDetails: () -> Void
    @State private var byMemory = false
    private static let rows = 3

    var body: some View {
        let now = monitor.latest, concerns = now?.concerns ?? []
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("This Mac").font(.system(size: 13, weight: .bold))
                if let concern = concerns.first {
                    Label(concern.text, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(IslandLight.failed.first)
                }
                Spacer()
                DetailsButton(action: openDetails)
            }
            HStack(spacing: 0) {
                ring("CPU", now?.cpu, .sound, isShort: concerns.contains { $0.vital == .cpu })
                ring("Memory", now?.memory.usedFraction, .files, isShort: concerns.contains { $0.vital == .memory })
                    .help(now.map { "\(Format.bytes($0.memory.used)) of \(Format.bytes($0.memory.total)) used" } ?? "")
                ring("Disk", now?.disk.usedFraction, .claude, isShort: concerns.contains { $0.vital == .disk })
                    .help(now.map { "\(Format.bytes($0.disk.available)) free of \(Format.bytes($0.disk.total))" } ?? "")
                // Before the first reading it isn't known yet whether this Mac has one.
                if now == nil || now?.battery != nil {
                    ring("Battery", now?.battery?.level, .calendar, isShort: concerns.contains { $0.vital == .battery }, symbol: now?.battery?.isCharging == true ? "bolt.fill" : nil)
                }
            }
            HStack(spacing: 14) {
                rate("arrow.down", "Download", now?.networkIn)
                rate("arrow.up", "Upload", now?.networkOut)
                Spacer(minLength: 0)
                if let battery = now?.battery, let minutes = battery.minutesRemaining {
                    Text(Format.duration(TimeInterval(minutes * 60)) + (battery.isCharging ? " to full" : " left"))
                }
            }
            .font(.system(size: 12)).monospacedDigit()
            .foregroundStyle(.white.opacity(0.65))
            apps(now)
        }
    }

    private func ring(_ name: String, _ level: Double?, _ light: IslandLight, isShort: Bool, symbol: String? = nil) -> some View {
        // In whole percent and with a short glide: drawing a ring's two colours is most of what the panel costs while it's open.
        let shown = ((level ?? 0) * 100).rounded() / 100
        return VStack(spacing: 7) {
            LightRing(level: min(1, shown), light: isShort ? .failed : light, lineWidth: 4.5)
                .frame(width: 54, height: 54)
                .animation(.easeOut(duration: 0.25), value: shown)
                .overlay { Text(level.map(Format.percent) ?? "–").font(.system(size: 14, weight: .bold)).monospacedDigit() }
            HStack(spacing: 3) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9)) }
                Text(name)
            }
            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(symbol == nil ? name : "\(name), charging")
        .accessibilityValue(level.map(Format.percent) ?? "")
    }

    private func rate(_ symbol: String, _ name: String, _ value: Double?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            Text(value.map(Format.rate) ?? "–")
        }
        // Wide enough for any number, so that what's next to it stays where it is.
        .frame(width: 92, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(value.map(Format.rate) ?? "")
    }

    private func apps(_ now: SystemSnapshot?) -> some View {
        let top = now?.topApps(byMemory: byMemory, limit: Self.rows) ?? []
        return VStack(spacing: 8) {
            HStack(spacing: 0) {
                Text("Uses the most").foregroundStyle(.white.opacity(0.65))
                Spacer()
                SortButton(title: "CPU", isChosen: !byMemory) { byMemory = false }.frame(width: 56, alignment: .trailing)
                SortButton(title: "Memory", isChosen: byMemory) { byMemory = true }.frame(width: 78, alignment: .trailing)
            }
            .font(.system(size: 12))
            // Always as many lines, so that the panel keeps its size.
            ForEach(0..<Self.rows, id: \.self) { n in
                if n < top.count { row(top[n]) } else { Color.clear.frame(height: 18) }
            }
        }
        .help("Your apps with everything that's part of them. CPU is the share of the whole Mac.")
    }

    private func row(_ app: AppUsage) -> some View {
        HStack(spacing: 0) {
            Group {
                if let icon = monitor.icon(app) { Image(nsImage: icon).resizable() } else { Image(systemName: "terminal.fill").font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)) }
            }
            .frame(width: 18, height: 18)
            .padding(.trailing, 8)
            Text(app.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(Format.percent(app.cpuPercent / 100 / Double(max(1, monitor.machine.cores)))).foregroundStyle(.white.opacity(byMemory ? 0.65 : 1)).frame(width: 40, alignment: .trailing)
            Text(Format.bytes(app.memoryBytes)).foregroundStyle(.white.opacity(byMemory ? 1 : 0.65)).frame(width: 78, alignment: .trailing)
        }
        .font(.system(size: 13)).monospacedDigit()
        .frame(height: 18)
        .accessibilityElement(children: .combine)
    }
}

/// A column's title. Clicking it puts the app that uses the most of it first.
private struct SortButton: View {
    let title: String
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if isChosen { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
                Text(title).fontWeight(isChosen ? .semibold : .regular)
            }
            .foregroundStyle(.white.opacity(isChosen ? 1 : 0.65))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort by \(title)")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private struct DetailsButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text("Details").font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(.white.opacity(isHovered ? 1 : 0.65))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help("Open System in AgentX")
    }
}
