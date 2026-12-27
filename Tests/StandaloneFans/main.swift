import Foundation

var checks = 0
func check(_ ok: Bool, _ what: String) { checks += 1; if !ok { print("FAILED: \(what)"); exit(1) } }

let fan = FanReading(id: 0, rpm: 2000, minimum: 1500, maximum: 5500, target: 0, manual: false)
let broken = FanReading(id: 0, rpm: 0, minimum: 0, maximum: 0, target: 0, manual: false)
func at(_ c: Double?) -> (String) -> Double? { { $0 == "cpu" ? c : nil } }
let curve = FanMode.temperature(sensor: "cpu", start: 50, full: 90)

// Speeds stay inside the fan's own range, and anything unclear goes to macOS.
check(FanPolicy.speed(.automatic, fan: fan, celsius: at(99)) == nil, "automatic holds nothing")
check(FanPolicy.speed(.fullSpeed, fan: fan, celsius: at(nil)) == 5500, "full speed is the maximum")
check(FanPolicy.speed(.fixed(rpm: 100), fan: fan, celsius: at(nil)) == 1500, "never under the minimum")
check(FanPolicy.speed(.fixed(rpm: 99_999), fan: fan, celsius: at(nil)) == 5500, "never over the maximum")
check(FanPolicy.speed(.fixed(rpm: .nan), fan: fan, celsius: at(nil)) == nil, "nonsense speed")
check(FanPolicy.speed(.fullSpeed, fan: broken, celsius: at(nil)) == nil, "fan without a range")
check(FanPolicy.speed(curve, fan: fan, celsius: at(40)) == 1500, "cool")
check(FanPolicy.speed(curve, fan: fan, celsius: at(70)) == 3500, "halfway")
check(FanPolicy.speed(curve, fan: fan, celsius: at(120)) == 5500, "hot")
check(FanPolicy.speed(curve, fan: fan, celsius: at(nil)) == nil, "sensor missing")
check(FanPolicy.speed(.temperature(sensor: "cpu", start: 80, full: 80), fan: fan, celsius: at(70)) == nil, "empty range")
check(FanPolicy.eased(from: 3000, to: 5000) == 5000 && FanPolicy.eased(from: 5000, to: 3000) == 4750 && FanPolicy.eased(from: 3100, to: 3000) == 3000, "easing")

// The heat guard needs real cooling before it lets go.
var heat = HeatGuard()
check(!heat.update(cpu: 94) && heat.update(cpu: 95) && heat.update(cpu: 86) && heat.update(cpu: nil) && !heat.update(cpu: 85), "heat guard")

// Lines survive the trip, and strange ones are refused.
for request in [FanWire.Request.hello, .automatic, .hold([0: 3200, 1: 3300])] {
    check(FanWire.decode(String(FanWire.encode(request).dropLast())) == request, "round trip")
}
for line in ["", "hold", "hold 0", "hold 0:-5", "hold 0:nan", "hold 12:3000", "hold 0:99999", "hold 0:1 0:2", "auto now", "rm -rf", "hold 0:3000:1"] {
    check(FanWire.decode(line) == nil, "refuses '\(line)'")
}

// The helper's own behavior.
let pretend = PretendFans(), keeper = FanKeeper(pretend)
check(keeper.answer("hello", from: 3, now: 0) == "ok version \(FanWire.version)" && !keeper.isHolding, "hello changes nothing")
check(keeper.answer("hold 0:3000 1:9000", from: 3, now: 0) == "ok holding" && pretend.held == [3000, 5800], "holds, inside the range")
check(keeper.answer("hold 0:2000", from: 4, now: 1).hasPrefix("error") && pretend.held == [3000, 5800], "a second app can't take over")
check(keeper.answer("auto", from: 4, now: 1) == "ok automatic" && keeper.isHolding, "or let go for the first")
check(keeper.answer("hold 1:3000", from: 3, now: 2) == "ok holding" && pretend.held == [nil, 3000], "a fan left out goes back")
pretend.cpu = 96; keeper.tick(now: 3)
check(pretend.held == [nil, 5800], "too hot means full speed")
pretend.cpu = 90; check(keeper.answer("hold 1:3000", from: 3, now: 4) == "ok hot" && pretend.held == [nil, 5800], "still hot")
pretend.cpu = 80; keeper.tick(now: 5); check(pretend.held == [nil, 3000], "cooled")
pretend.held[1] = nil; keeper.tick(now: 6); check(pretend.held == [nil, 3000], "holds again if something reset the fan")
keeper.tick(now: 13); check(keeper.isHolding, "nine quiet seconds")
keeper.tick(now: 14.5); check(!keeper.isHolding && pretend.held == [nil, nil], "over ten quiet seconds")
_ = keeper.answer("hold 0:3000", from: 3, now: 20); keeper.left(4); check(keeper.isHolding, "another app leaving")
keeper.left(3); check(!keeper.isHolding && pretend.held == [nil, nil], "the app leaving")
check(keeper.answer("hold 5:3000", from: 3, now: 30).hasPrefix("error") && !keeper.isHolding, "unknown fan")
pretend.refuses = true; check(keeper.answer("hold 0:3000", from: 3, now: 31).hasPrefix("error") && !keeper.isHolding, "refused by the Mac")
pretend.refuses = false; pretend.held = [5300, nil]
check(keeper.answer("auto", from: 3, now: 40) == "ok automatic" && pretend.held == [nil, nil], "clears a speed another app left behind")
check(FanTemperature.label(50, fahrenheit: true) == "122°F" && FanTemperature.label(49.6, fahrenheit: false) == "50°C", "units")
print("Fan checks passed: \(checks)")
