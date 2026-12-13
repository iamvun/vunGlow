#!/bin/bash
# Проверка правил нагрева (HeatLogic) на придуманных сценариях: что и на какой секунде покажется.
set -e
cd "$(dirname "$0")/.."
mkdir -p build/heat
{ echo "import Foundation"; sed -n '/HEAT-BEGIN/,/HEAT-END/p' Sources/main.swift; cat <<'SWIFT'
func run(_ name: String, _ ev: [(Double, Int)], until: Double, expect: String) {
    var h = HeatLogic(), i = 0, out: [String] = []
    for k in 0...Int(until * 10) {
        let t = Double(k) / 10
        while i < ev.count, ev[i].0 <= t { h.set(ev[i].1, now: t); i += 1 }
        while let a = h.step(now: t) { out.append("\(a)@\(Int(t.rounded()))") }
    }
    let got = out.joined(separator: " ")
    print(got == expect ? "ОК  " : "СБОЙ", name, "→", got.isEmpty ? "тишина" : got, got == expect ? "" : "(ждали: \(expect))")
    if got != expect { failed = true }
}
var failed = false
run("рендер, потом остыл", [(0,1),(600,0)], until: 900, expect: "warm@5 cool@605")
run("прыжки каждые 3 с", (0..<200).map { (Double($0) * 3, ($0 + 1) % 2) }, until: 600, expect: "")
run("прыжки каждые 20 с, 10 мин", (0..<30).map { (Double($0) * 20, ($0 + 1) % 2) }, until: 600, expect: "warm@5 cool@25 warm@325 cool@345")
run("тёплый и после паузы", [(0,1),(20,0),(60,1)], until: 600, expect: "warm@5 cool@25 warm@325")
run("перегрев сразу", [(0,2),(100,1),(200,0)], until: 300, expect: "alarmOn@5 alarmOff@130 cool@205")
run("перегрев в паузе", [(0,1),(20,0),(60,2)], until: 100, expect: "warm@5 cool@25 alarmOn@65")
let flicker: [(Double, Int)] = (0..<20).map { i in (Double(i) * 10, i % 2 + 1) }
run("serious мигает каждые 10 с", flicker, until: 195, expect: "warm@5 alarmOn@15")
run("перегрев → сразу норма", [(0,3),(60,0)], until: 100, expect: "alarmOn@5 cool@65")
exit(failed ? 1 : 0)
SWIFT
} > build/heat/main.swift
swiftc build/heat/main.swift -o build/heat/test && build/heat/test
