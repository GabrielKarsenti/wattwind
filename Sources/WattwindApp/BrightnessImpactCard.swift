import SwiftUI
import WattwindCore

struct BrightnessImpactCard: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var controller: DisplayBrightnessController
    @Environment(\.openWindow) private var openWindow

    private var summary: BrightnessImpactSummary { model.brightnessImpact }
    private var builtIn: BrightnessDisplay? { controller.displays.first(where: { $0.builtIn }) }
    private var remainingWh: Double { model.batterySnapshot?.remainingWh ?? 0 }
    private var fullWh: Double { model.batterySnapshot?.fullWh ?? 0 }

    var body: some View {
        Card(title: "Brightness & battery life") {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sun.max.fill").font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    if let percent = controller.extendedLevel {
                        Text("Estimated brightness: ≈\(Int(percent.rounded()))%")
                            .font(.system(size: 14, weight: .semibold))
                    } else {
                        Text("Built-in display brightness unavailable")
                    }
                    if model.batterySnapshot?.externalConnected == true {
                        Text("Plugged in — battery comparisons record when unplugged.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if let power = model.liveWatts, !power.isCharging {
                        Text(String(format: "Your Mac is drawing %.1f W at this brightness.", power.watts))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Button("Adjust…") {
                    openWindow(id: "displayBrightness")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .controlSize(.small)
            }
            .padding(.bottom, 8)

            Text("100% = normal maximum · extra brightness goes up to 200%")
                .font(.caption).foregroundStyle(.secondary)
            if let level = controller.extendedLevel {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.15))
                        Capsule().fill(level > 100 ? Color.orange : Color.accentColor)
                            .frame(width: geometry.size.width * min(1, max(0, level / 200)))
                        Rectangle().fill(Color.primary.opacity(0.5)).frame(width: 1)
                            .offset(x: geometry.size.width / 2)
                    }
                }.frame(height: 8).accessibilityLabel("Estimated brightness \(Int(level.rounded())) percent; normal maximum 100 percent")
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Text("0%")
                        Text("100%").position(x: geometry.size.width / 2, y: 6)
                        Text("200%").frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }.frame(height: 14)
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Text("Observed battery use by brightness")
                .font(.system(size: 13, weight: .semibold))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text("Brightness")
                    Text("Mac draw")
                    Text("Drain / hour")
                    Text("Battery left")
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(summary.bands.filter { $0.id < 5 || $0.seconds > 0 }) { band in
                    GridRow {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(band.label).font(.system(size: 13, weight: .medium))
                            Text("\(Int(band.seconds / 60)) comparable min")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(wattsLabel(band))
                        Text(drainLabel(band))
                        Text(runtimeLabel(band))
                    }
                    .font(.system(size: 12)).monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)

            if let cpu = summary.cpuBand {
                Text("Comparing \(cpuLabel(cpu)) CPU load and the same number of connected displays · \(NSLocalizedString(model.range.displayKey, comment: ""))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if summary.bands.filter({ $0.ready }).count < 2 {
                Text("Collecting measurements: each brightness range needs 5 comparable minutes on battery. Brightness above 100% uses the same scale.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Estimated level = macOS brightness × display gamma gain, including extra brightness from Wattwind or Vivid. This is a control-level estimate, not measured nits; HDR limits, temperature and color profiles can affect actual light output. Battery left uses current charge at observed Mac draw; app activity and screen content also affect it.")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func wattsLabel(_ band: BrightnessBand) -> String {
        guard band.ready, let watts = band.averageWatts else { return "—" }
        return String(format: "%.1f W", watts)
    }
    private func drainLabel(_ band: BrightnessBand) -> String {
        guard band.ready, let watts = band.averageWatts, fullWh > 0 else { return "—" }
        return String(format: "≈%.1f%%", watts / fullWh * 100)
    }
    private func runtimeLabel(_ band: BrightnessBand) -> String {
        guard band.ready, let watts = band.averageWatts, watts > 0, remainingWh > 0 else { return "—" }
        return "≈\(model.runtimeLabel(Int(remainingWh / watts * 60)))"
    }
    private func cpuLabel(_ band: Int) -> String {
        ["0–9%", "10–29%", "30–59%", "60–100%"][min(3, max(0, band))]
    }
}
