// Рисует иконку vunGlow: сама иконка — экран с вырезом, по его краю течёт свет (ярче справа вверху, где «стучат» уведомления).
// Запуск: swiftc -O tools/make_icon.swift -o build/make_icon && build/make_icon  → Resources/vunGlow.icns и docs/icon.png
// Каждый размер рисуется отдельно: в мелких свет толще, а вырез крупнее — иначе они пропадают.
import AppKit

typealias V = SIMD3<Double>
func lin(_ r: Double, _ g: Double, _ b: Double) -> V { V(pow(r / 255, 2.2), pow(g / 255, 2.2), pow(b / 255, 2.2)) }
func mix(_ a: V, _ b: V, _ k: Double) -> V { a + (b - a) * k }
func ss(_ t: Double) -> Double { let x = max(0, min(1, t)); return x * x * (3 - 2 * x) }

let half = 412.0                                        // сетка иконок macOS: плашка 824×824 на холсте 1024
let cyan = lin(64, 180, 255), magenta = lin(232, 74, 255), blue = lin(52, 92, 255), orange = lin(255, 120, 84)

/// Скруглённый прямоугольник; p > 2 — «непрерывные» углы, как у иконок Apple.
func roundRect(_ x: Double, _ y: Double, _ hw: Double, _ hh: Double, _ r: Double, _ p: Double) -> Double {
    let qx = abs(x) - (hw - r), qy = abs(y) - (hh - r)
    return pow(pow(max(qx, 0), p) + pow(max(qy, 0), p), 1 / p) + min(max(qx, qy), 0) - r
}

/// Цвет в точке (координаты от центра холста): линейный RGB и накрытие плашкой. light/notch — поправки мелких размеров.
func shade(_ x: Double, _ y: Double, light w: Double, notch n: Double) -> (V, Double) {
    let plate = roundRect(x, y, half, half, 200, 2.5)
    let nw = 104 * n, nh = 66 * n
    let cut = roundRect(x, y + half, nw, nh, 26 * n, 2.3)          // вырез камеры
    // расстояние внутрь от края; у ореола углы сглажены, чтобы не было диагональных изломов
    let k = 62.0
    let soft = -k * log(exp(-(half - x) / k) + exp(-(half + x) / k) + exp(-(half - y) / k) + exp(-(half + y) / k))
    let round = hypot(x / 1.25, max(0, y + half - nh * 0.3)) - nw * 0.62          // вырез для ореола — мягкое пятно, без «коробки»
    let d = max(0, min(-plate, cut)), dh = max(0, -44 * log(exp(-max(soft, 0) / 44) + exp(-max(round, 0) / 44) * 0.8))
    let u = ss((x + half) / (2 * half)), v = ss((y + half) / (2 * half))
    let col = mix(mix(cyan, magenta, u), mix(blue, orange, u), v)
    let near = exp(-pow(hypot(x - half, y + half) / 470, 2))       // правый верхний угол — «нажатие»
    let calm = 1 - 0.45 * exp(-pow(max(cut, 0) / 70, 2))           // у выреза спокойнее, без белого пятна
    let I = (0.55 + 0.75 * near) * calm, t = w * (1 + 0.55 * near)
    let core = exp(-pow(d / (8.5 * t), 1.6)), mid = exp(-pow(dh / (30 * t), 1.2)), halo = exp(-pow(dh / (80 * t), 1.5))
    var c = mix(lin(17, 17, 30), lin(7, 7, 14), (y + half) / (2 * half))
    c += col * (I * (1.75 * mid + 0.42 * halo)) + (col * 0.75 + V(repeating: 0.4)) * (1.4 * I * core)
    if cut < 0 { c = lin(3, 3, 6) }
    // мягкое сжатие ярких мест, как на плёнке
    c = V(1 - exp(-1.25 * c.x), 1 - exp(-1.25 * c.y), 1 - exp(-1.25 * c.z)) / 0.865
    return (c, plate < 0 ? 1 : 0)
}

func render(_ size: Int) -> CGImage {
    let ss = size >= 512 ? 3 : 8
    let w = size <= 16 ? 1.5 : size <= 32 ? 1.3 : size <= 64 ? 1.12 : 1.0
    let n = size <= 16 ? 1.5 : size <= 32 ? 1.3 : size <= 64 ? 1.12 : 1.0
    var px = [UInt8](repeating: 0, count: size * size * 4)
    px.withUnsafeMutableBufferPointer { buf in
        let out = buf.baseAddress!
        DispatchQueue.concurrentPerform(iterations: size) { j in
            for i in 0..<size {
                var sum = V(repeating: 0), a = 0.0
                for sj in 0..<ss { for si in 0..<ss {
                    let k = 1024 / Double(size * ss)
                    let (c, m) = shade((Double(i * ss + si) + 0.5) * k - 512, (Double(j * ss + sj) + 0.5) * k - 512, light: w, notch: n)
                    sum += c * m; a += m
                } }
                guard a > 0 else { continue }
                let c = sum / a, A = a / Double(ss * ss)
                // лёгкий шум против ступенек на тёмном градиенте
                var h = UInt32(truncatingIfNeeded: i &* 374761393 &+ j &* 668265263); h = (h ^ (h >> 13)) &* 1274126177
                let dither = size >= 128 ? Double((h ^ (h >> 16)) % 1000) / 1000 - 0.5 : 0
                for q in 0..<3 {
                    let s = pow(max(0, min(1, c[q])), 1 / 2.2) * 255 + dither
                    out[(j * size + i) * 4 + q] = UInt8(max(0, min(255, s * A)).rounded())
                }
                out[(j * size + i) * 4 + 3] = UInt8((A * 255).rounded())
            }
        }
    }
    return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
}

let set = "build/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
func save(_ img: CGImage, _ path: String) {
    try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
for s in [16, 32, 128, 256, 512] {
    save(render(s), "\(set)/icon_\(s)x\(s).png")
    save(render(s * 2), "\(set)/icon_\(s)x\(s)@2x.png")
}
save(render(256), "docs/icon.png")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set, "-o", "Resources/vunGlow.icns"]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "ok → Resources/vunGlow.icns, docs/icon.png" : "iconutil не справился")
