// Рисует иконку vunGlow: тёмный «экран» со свечением по краям.
// Запуск: swift tools/make_icon.swift  → Resources/AppIcon.icns
import AppKit

let S = 1024
let outDir = "Resources/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func sdRoundRect(_ x: Double, _ y: Double, cx: Double, cy: Double, hw: Double, hh: Double, r: Double) -> Double {
    let qx = abs(x - cx) - (hw - r), qy = abs(y - cy) - (hh - r)
    return hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - r
}

// цвета по кругу (как у свечения): голубой → фиолетовый → розовый → голубой
let stops: [(Double, Double, Double)] = [(70, 150, 255), (150, 110, 255), (255, 95, 170), (110, 190, 255), (70, 150, 255)]
func conic(_ a: Double) -> (Double, Double, Double) {
    let t = a * Double(stops.count - 1)
    let i = min(Int(t), stops.count - 2), f = t - Double(i)
    let s = f * f * (3 - 2 * f)
    let p = stops[i], q = stops[i + 1]
    return (p.0 + (q.0 - p.0) * s, p.1 + (q.1 - p.1) * s, p.2 + (q.2 - p.2) * s)
}

var px = [UInt8](repeating: 0, count: S * S * 4)
let c = Double(S) / 2
let plate = 412.0, plateR = 185.0          // сетка иконок macOS: 824×824 с отступом 100
let screen = 318.0, screenR = 96.0          // «экран» внутри
for y in 0..<S {
    for x in 0..<S {
        let X = Double(x) + 0.5, Y = Double(y) + 0.5
        let dPlate = sdRoundRect(X, Y, cx: c, cy: c, hw: plate, hh: plate, r: plateR)
        let cover = max(0, min(1, 0.5 - dPlate))            // сглаженный край плашки
        guard cover > 0 else { continue }
        // фон: глубокий тёмно-синий с лёгким градиентом сверху вниз
        let g = Y / Double(S)
        var r = 14 + 10 * (1 - g), gg = 16 + 10 * (1 - g), b = 30 + 22 * (1 - g)
        // свечение внутрь от края «экрана»
        let d = sdRoundRect(X, Y, cx: c, cy: c, hw: screen, hh: screen, r: screenR)
        let ang = (atan2(Y - c, X - c) / (2 * .pi) + 0.5)
        let col = conic(ang)
        let inside = d < 0 ? exp(-pow(-d / 46, 1.5)) : exp(-pow(d / 14, 2)) * 0.9
        let rim = exp(-pow(abs(d) / 5, 2)) * 0.55
        let k = min(1, inside * 0.95 + rim)
        r += (col.0 - r) * k; gg += (col.1 - gg) * k; b += (col.2 - b) * k
        // мягкий блик сверху плашки
        let sheen = max(0, 1 - Y / 360) * 0.06
        r += (255 - r) * sheen; gg += (255 - gg) * sheen; b += (255 - b) * sheen
        let i = (y * S + x) * 4
        px[i] = UInt8(min(255, r * cover)); px[i + 1] = UInt8(min(255, gg * cover))
        px[i + 2] = UInt8(min(255, b * cover)); px[i + 3] = UInt8(255 * cover)
    }
}

let data = Data(px)
let img = CGImage(width: S, height: S, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: S * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!

func save(_ size: Int, _ name: String) {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
}
for s in [16, 32, 128, 256, 512] {
    save(s, "icon_\(s)x\(s)")
    save(s * 2, "icon_\(s)x\(s)@2x")
}
print("ok")
