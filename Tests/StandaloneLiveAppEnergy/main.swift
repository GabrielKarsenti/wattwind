import Foundation
func counter(_ id: String, _ path: String, _ value: UInt64) -> LiveEnergyCounter {
    .init(processID: id, appPath: path, name: path, energy: value)
}
let before = [counter("1:old","A",100),counter("2","A",10),counter("3","B",100),counter("4","C",200)]
let after = [counter("1:old","A",130),counter("2","A",30),counter("3","B",150),counter("4","C",200),counter("5:new","D",10000)]
let rows = LiveAppEnergy.topFive(previous: before,current: after)
precondition(rows.count == 2 && rows.allSatisfy { abs($0.percent - 50) < 0.001 })
let reset = LiveAppEnergy.topFive(previous: before,current: [counter("1:old","A",1),counter("1:new","A",9999)])
precondition(reset.isEmpty)
let prior = (0..<6).map { counter("\($0)","App\($0)",0) }
let latest = (0..<6).map { counter("\($0)","App\($0)",UInt64($0+1)) }
let top = LiveAppEnergy.topFive(previous: prior,current: latest)
precondition(top.count == 5 && top.first?.appPath == "App5")
precondition(abs(top.reduce(0) { $0 + $1.percent } - 2000.0/21) < 0.001)
precondition(LiveAppEnergy.topFive(previous: [],current: latest).isEmpty)
print("PASS: helper grouping, current deltas rather than lifetime counters, inactive/new/restarted processes excluded, counter reset rejection, top-five cap and all-app denominator.")
