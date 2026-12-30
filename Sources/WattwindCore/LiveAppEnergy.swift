import Foundation

public struct LiveEnergyCounter {
    public let processID: String
    public let appPath: String
    public let name: String
    public let energy: UInt64
    public init(processID: String, appPath: String, name: String, energy: UInt64) {
        self.processID = processID; self.appPath = appPath; self.name = name; self.energy = energy
    }
}

public struct LiveAppEnergyShare: Identifiable {
    public var id: String { appPath }
    public let appPath: String
    public let name: String
    public let percent: Double
}

public enum LiveAppEnergy {
    public static func topFive(previous: [LiveEnergyCounter], current: [LiveEnergyCounter]) -> [LiveAppEnergyShare] {
        let baseline = Dictionary(previous.map { ($0.processID, $0) }, uniquingKeysWith: { _, new in new })
        var totals: [String: (name: String, energy: Double)] = [:]
        for value in current {
            guard let last = baseline[value.processID], last.appPath == value.appPath,
                  value.energy > last.energy else { continue }
            let delta = Double(value.energy - last.energy)
            let old = totals[value.appPath]?.energy ?? 0
            totals[value.appPath] = (value.name, old + delta)
        }
        let allAppEnergy = totals.values.reduce(0) { $0 + $1.energy }
        guard allAppEnergy > 0 else { return [] }
        var shares: [LiveAppEnergyShare] = totals.map { path, value in
            LiveAppEnergyShare(appPath: path, name: value.name, percent: value.energy / allAppEnergy * 100)
        }
        shares.sort { (a: LiveAppEnergyShare, b: LiveAppEnergyShare) -> Bool in
            a.percent == b.percent ? a.appPath < b.appPath : a.percent > b.percent
        }
        return Array(shares.prefix(5))
    }
}
