import Foundation
func frame(_ t: Int64, _ p: Int, _ battery: Bool = true, _ e: [String: Double] = [:]) -> BatteryUsageFrame {
    .init(timestamp: t, percent: p, onBattery: battery, energy: e)
}
func check(_ x: Double, _ y: Double) { precondition(abs(x-y) < 0.000001, "Expected \(y), got \(x)") }
let basic = BatteryUsageEstimate.calculate([frame(0,100),frame(60,90,true,["Messages":60,"Chrome":40])], since: 0)
check(basic.pointsByKey["Messages"]!,6)
check(basic.pointsByKey["Chrome"]!,4)
check(basic.observedDrop,10)
let plateau = BatteryUsageEstimate.calculate([frame(0,100),frame(60,100,true,["A":9]),frame(120,99,true,["B":1])], since:0)
check(plateau.pointsByKey["A"]!,0.9)
check(plateau.pointsByKey["B"]!,0.1)
let charging = BatteryUsageEstimate.calculate([frame(0,100),frame(60,90,true,["A":1]),frame(120,95,false,["B":999]),frame(180,100,false),frame(240,100),frame(300,95,true,["C":1])], since:0)
check(charging.pointsByKey["A"]!,10)
check(charging.pointsByKey["B"] ?? 0,0)
check(charging.pointsByKey["C"]!,5)
check(charging.observedDrop,15)
let gap = BatteryUsageEstimate.calculate([frame(0,100),frame(3600,80,true,["A":1])], since:0)
check(gap.unattributedDrop,20)
check(gap.pointsByKey["A"] ?? 0,0)
let missing = BatteryUsageEstimate.calculate([frame(0,100),frame(60,98)],since:0)
check(missing.unattributedDrop,2)
let bounded = BatteryUsageEstimate.calculate([frame(0,100),frame(60,90,true,["A":1]),frame(120,80,true,["B":1])],since:100)
check(bounded.pointsByKey["A"] ?? 0,0)
check(bounded.pointsByKey["B"]!,10)
let recovery = BatteryUsageEstimate.calculate([frame(0,98),frame(60,99,true,["A":1000]),frame(120,98,true,["B":1])],since:0)
check(recovery.pointsByKey["A"] ?? 0,0)
check(recovery.pointsByKey["B"]!,1)
for result in [basic,plateau,charging,gap,missing,bounded,recovery] {
    check(result.pointsByKey.values.reduce(0,+) + result.unattributedDrop,result.observedDrop)
}
print("PASS: 7 battery attribution scenarios; charging excluded, plateau weighted, gaps unattributed, range bounded, conservation verified.")
