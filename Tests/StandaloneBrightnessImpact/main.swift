import Foundation
func sample(_ t: Int64, brightness: Double? = 30, watts: Double? = 10, battery: Bool = true, awake: Bool = true, screens: Int = 1, cpu: Double? = 5, uptime: Double? = nil, vivid: Bool? = false) -> DisplayPowerSample {
    .init(timestamp: t, brightness: brightness, watts: watts, onBattery: battery, awake: awake, displayCount: screens, cpuPercent: cpu, uptime: uptime ?? Double(t), vividRunning: vivid)
}
func equal(_ x: Double, _ y: Double) { precondition(abs(x-y) < 0.000001, "Expected \(y), got \(x)") }
var observations: [DisplayPowerSample] = []
for i in 0...5 { observations.append(sample(Int64(i * 60))) }
for i in 6...11 { observations.append(sample(Int64(i * 60), brightness: 80, watts: 20)) }
let comparison = BrightnessImpactSummary.calculate(observations)
precondition(comparison.bands[0].ready && comparison.bands[2].ready)
equal(comparison.bands[0].averageWatts!,10)
equal(comparison.bands[2].averageWatts!,20)
equal(comparison.bands[0].seconds,300)
equal(comparison.bands[2].seconds,300)
let weighted = BrightnessImpactSummary.calculate([sample(0),sample(60,watts:20),sample(180,watts:20)])
equal(weighted.bands[0].averageWatts!, 3300.0/180)
precondition(!weighted.bands[0].ready)
let charging = BrightnessImpactSummary.calculate([sample(0,battery:false),sample(60),sample(120)])
equal(charging.bands[0].seconds,60)
let asleep = BrightnessImpactSummary.calculate([sample(0),sample(60,uptime:0)])
equal(asleep.observedSeconds,0)
let gap = BrightnessImpactSummary.calculate([sample(0),sample(3600)])
equal(gap.observedSeconds,0)
let transition = BrightnessImpactSummary.calculate([sample(0),sample(60,brightness:80)])
equal(transition.observedSeconds,0)
let cpu = BrightnessImpactSummary.calculate([sample(0),sample(60),sample(120,cpu:50)])
equal(cpu.bands[0].seconds,60)
precondition(cpu.cpuBand == 2)
let display = BrightnessImpactSummary.calculate([sample(0),sample(60,screens:2),sample(120,screens:2)])
equal(display.bands[0].seconds,60)
let unavailable = BrightnessImpactSummary.calculate([sample(0,brightness:nil),sample(60)])
equal(unavailable.observedSeconds,0)
let empty = BrightnessImpactSummary.calculate([])
precondition(empty.cpuBand == nil && empty.bands.allSatisfy { !$0.ready })
print("PASS: brightness comparisons, weighted draw, readiness, charging exclusion, sleep/gap rejection, transitions, CPU matching, display matching, missing values and empty history.")


// A single level scale regardless of which application supplies the gain.
for (level, expected) in [(100.0,2),(125,3),(150,4),(200,5),(220,5)] {
    var values = (0...5).map { sample(Int64($0*60), vivid: true) }
    for i in values.indices { values[i].extendedBrightness = level }
    let result = BrightnessImpactSummary.calculate(values)
    equal(result.bands[expected].seconds,300)
    precondition(result.bands[expected].ready)
}
var together = [sample(0),sample(60,vivid:true),sample(120)]
for i in together.indices { together[i].extendedBrightness = 145 }
let unified = BrightnessImpactSummary.calculate(together)
equal(unified.bands[4].seconds,120)
let unknown = BrightnessImpactSummary.calculate([sample(0,vivid:true),sample(60,vivid:true)])
equal(unknown.observedSeconds,0)
let old = BrightnessImpactSummary.calculate([sample(0,vivid:nil),sample(60,vivid:nil)])
equal(old.observedSeconds,0)
let invalid = BrightnessImpactSummary.calculate([sample(0,brightness: -.infinity),sample(60,brightness: -.infinity)])
equal(invalid.observedSeconds,0)
print("PASS: unified extended scale, exact boundaries, gain-based samples regardless of app state, unknown boost/history and invalid readings excluded.")
