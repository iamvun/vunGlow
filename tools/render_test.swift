// Проверка качества свечения без экрана: рисует кадры событий шейдером в картинки.
// Сборка и запуск: tools/render_test.sh  → build/render/*.png
import AppKit
import SwiftUI
import Metal

enum RenderTest {
    static let out = URL(fileURLWithPath: "build/render", isDirectory: true)

    static func run() {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if CommandLine.arguments.dropFirst().first == "ui" { renderSettings(); return }
        if CommandLine.arguments.dropFirst().first == "strips" { renderStrips(); return }
        if CommandLine.arguments.dropFirst().first == "notify" { renderNotify(); return }
        guard let r = GlowRenderer() else { print("Metal недоступен"); exit(1) }
        // экран MacBook Air 13" с вырезом; scale 2 — как на настоящем Retina
        // по умолчанию — Air 13"; VUNGLOW_SCREEN=15 — Air 15" (1710×1112 pt)
        let big = ProcessInfo.processInfo.environment["VUNGLOW_SCREEN"] == "15"
        let notchW: CGFloat = big ? 200 : 186, H: CGFloat = big ? 1112 : 956, W: CGFloat = big ? 1710 : 1470
        let geo = ScreenGeometry(size: CGSize(width: W, height: H), scale: 2,
                                 notch: CGRect(x: (W - notchW) / 2, y: 0, width: notchW, height: 32))
        let engine = Engine(headless: true)
        let dark: (Double, Double, Double) = (12, 16, 32), light: (Double, Double, Double) = (232, 237, 245)
        let w = Int(geo.size.width * geo.scale), h = Int(geo.size.height * geo.scale)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: GlowRenderer.pixelFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let tex = r.device.makeTexture(descriptor: desc)!

        let args = CommandLine.arguments
        let theme = args.count > 1 ? Theme(rawValue: args[1]) ?? .radiance : .radiance
        Settings.shared.theme = theme
        let frames: [(Effect, Double)] = [
            (Effects.airpodsOn, 0.1), (Effects.airpodsOn, 0.45), (Effects.airpodsOn, 1.0), (Effects.airpodsOn, 1.6),
            (Effects.airpodsOn, 2.2), (Effects.charging(fromLow: true), 0.3), (Effects.charging(fromLow: true), 1.0),
            (Effects.charging(fromLow: true), 2.0), (Effects.battery15, 0.07), (Effects.focusOn, 1.6),
            (Effects.hot, 1.5), (Effects.notification(tint: fromOne((42, 171, 238))), 0.32),
            (Effects.notification(tint: fromOne((42, 171, 238))), 0.9), (Effects.airpodsAway, 1.2),
        ]
        var tiles: [CGImage] = []
        for (i, (fx, t)) in frames.enumerated() {
            guard let u = engine.uniformsAt(fx, t: t, geo: geo) else { continue }
            let cb = r.queue.makeCommandBuffer()!
            r.encode(u, into: tex, on: cb)
            cb.commit(); cb.waitUntilCompleted()
            let bg = (i == frames.count - 1) ? light : dark
            let img = composite(tex, w, h, bg)
            if i == 1 || i == 6 || i == 8 || i == 11 { save(img, "full_\(fx.id)_\(t)\(big ? "_15" : "")") }
            tiles.append(img)
            if i == 1 {
                save(img.cropping(to: CGRect(x: 0, y: 0, width: 360, height: 360))!, "crop_corner")
                save(img.cropping(to: CGRect(x: w / 2 - 300, y: 0, width: 600, height: 220))!, "crop_notch")
                save(img.cropping(to: CGRect(x: 0, y: h / 2 - 300, width: 300, height: 600))!, "crop_left_ear")
            }
            if i == 11 { save(img.cropping(to: CGRect(x: w - 700, y: 0, width: 700, height: 500))!, "crop_notification") }
            if i == 6 { save(img.cropping(to: CGRect(x: 0, y: h / 2, width: 300, height: 700))!, "crop_port") }
        }
        // общий лист 4×3 (уменьшено в 4 раза)
        let tw = w / 4, th = h / 4, cols = 4, rows = (tiles.count + cols - 1) / cols
        let ctx = CGContext(data: nil, width: tw * cols, height: th * rows, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        for (i, t) in tiles.enumerated() {
            let x = (i % cols) * tw, y = (rows - 1 - i / cols) * th
            ctx.draw(t, in: CGRect(x: x, y: y, width: tw, height: th))
        }
        save(ctx.makeImage()!, "sheet_\(theme.rawValue)\(big ? "_15" : "")")
        print("ok → \(out.path)")
    }

    /// Раскадровка: каждое событие — ряд из 8 кадров от начала до конца (экран 13", в половину разрешения).
    /// tools/render_test.sh notify → build/render/notify_sheet.png: уведомления цветами иконок (тёмный и светлый фон)
    static func renderNotify() {
        guard let r = GlowRenderer() else { return }
        let W: CGFloat = 1470, H: CGFloat = 956
        let geo = ScreenGeometry(size: CGSize(width: W, height: H), scale: 1, notch: CGRect(x: (W - 186) / 2, y: 0, width: 186, height: 32))
        let engine = Engine(headless: true)
        let w = Int(W), h = Int(H)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: GlowRenderer.pixelFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = r.device.makeTexture(descriptor: desc)!
        let apps: [(String, [String])] = [
            ("YouTube", ["E60430", "F0F3FA"]), ("Gmail", ["E65248", "25E694", "2F9DE6", "E69F1F"]),
            ("Bybit", ["E6912B", "F0F3FA", "000000"]), ("WhatsApp", ["04E65C", "F0F3FA"]),
            ("Telegram", ["0EABE6", "F0F3FA"]), ("Instagram", ["E68315", "F0F3FA", "E60F8F", "CF14E6"]),
            ("TikTok", ["E62F53", "F0F3FA", "2FE6E2", "000000"]), ("ChatGPT", ["F0F3FA", "000000"]),
        ]
        let cw = 560, ch = 330
        var tiles: [CGImage] = []
        for bg in [(12.0, 16.0, 32.0), (232.0, 237.0, 245.0)] {
            for (name, hx) in apps {
                let cs = hx.compactMap(hexToRGB)
                var fx = Effects.notification(tint: AppTint.palette(cs)); fx.ink = cs.contains { $0 == AppTint.black }
                guard let u = engine.uniformsAt(fx, t: 0.4, geo: geo) else { continue }
                let cb = r.queue.makeCommandBuffer()!
                r.encode(u, into: tex, on: cb); cb.commit(); cb.waitUntilCompleted()
                tiles.append(composite(tex, w, h, bg).cropping(to: CGRect(x: w - cw, y: 0, width: cw, height: ch))!)
                if ["Gmail", "Bybit", "ChatGPT"].contains(name) { save(tiles.last!, "notify_\(name)_\(bg.0 < 100 ? "dark" : "light")") }
            }
        }
        let cols = apps.count, ctx = CGContext(data: nil, width: cw / 2 * cols, height: ch / 2 * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        for (i, t) in tiles.enumerated() {
            ctx.draw(t, in: CGRect(x: (i % cols) * cw / 2, y: (1 - i / cols) * ch / 2, width: cw / 2, height: ch / 2))
        }
        save(ctx.makeImage()!, "notify_sheet")
        print("ok notify: " + apps.map(\.0).joined(separator: ", "))
    }

    /// tools/render_test.sh strips [id …]  → build/render/strip_<id>.png
    static func renderStrips() {
        guard let r = GlowRenderer() else { print("Metal недоступен"); exit(1) }
        let W: CGFloat = 1470, H: CGFloat = 956
        let geo = ScreenGeometry(size: CGSize(width: W, height: H), scale: 0.5,
                                 notch: CGRect(x: (W - 186) / 2, y: 0, width: 186, height: 32))
        let engine = Engine(headless: true)
        let w = Int(W * 0.5), h = Int(H * 0.5)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: GlowRenderer.pixelFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = r.device.makeTexture(descriptor: desc)!
        let only = Set(CommandLine.arguments.dropFirst(2))
        var list = Effects.demo + [Effects.charging(fromLow: false)]
        list[3].id = "chgLow"
        for fx in list where only.isEmpty || only.contains(fx.id) {
            let n = 8, D = fx.duration
            let ctx = CGContext(data: nil, width: w * 4 + 30, height: h * 2 + 10, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(gray: 0.5, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w * 4 + 30, height: h * 2 + 10))
            for i in 0..<n {
                let t = [0.04, 0.1, 0.2, 0.35, D * 0.4, D * 0.6, D * 0.8, D * 0.95][i]   // начало подробно — ищем вспышки
                guard let u = engine.uniformsAt(fx, t: t, geo: geo) else { continue }
                let cb = r.queue.makeCommandBuffer()!
                r.encode(u, into: tex, on: cb); cb.commit(); cb.waitUntilCompleted()
                let img = composite(tex, w, h, (12, 16, 32))
                profile(tex, w, h, t)
                ctx.draw(img, in: CGRect(x: (i % 4) * (w + 10), y: (1 - i / 4) * (h + 10), width: w, height: h))
            }
            save(ctx.makeImage()!, "strip_\(fx.id)")
            print("strip \(fx.id) \(D) s")
        }
    }

    /// Яркость у края по 24 точкам контура (с середины низа против часовой: правый край вверх, верх, левый вниз), 0–9.
    static func profile(_ tex: MTLTexture, _ w: Int, _ h: Int, _ t: Double) {
        var src = [UInt8](repeating: 0, count: w * h * 4)
        src.withUnsafeMutableBytes { tex.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        func a(_ x: Int, _ y: Int) -> Int {            // максимум альфы в полосе 6 px у края
            var m = 0
            for k in 1...6 {
                let xx = x == 0 ? k : (x == w - 1 ? w - 1 - k : x), yy = y == 0 ? k + 1 : (y == h - 1 ? h - 1 - k : y)
                let px = min(w - 1, max(0, xx)), py = min(h - 1, max(0, yy))
                m = max(m, Int(src[(py * w + px) * 4 + 3]))
            }
            return m
        }
        let P = 2.0 * Double(w + h)
        var line = ""
        for i in 0..<24 {
            var d = Double(i) / 24 * P  // от середины низа
            var x = 0, y = 0
            if d < Double(w) / 2 { x = w / 2 + Int(d); y = h - 1 }
            else if (d - Double(w) / 2) < Double(h) { d -= Double(w) / 2; x = w - 1; y = h - 1 - Int(d) }
            else if (d - Double(w) / 2 - Double(h)) < Double(w) { d -= Double(w) / 2 + Double(h); x = w - 1 - Int(d); y = 0 }
            else if (d - 1.5 * Double(w) - Double(h)) < Double(h) { d -= 1.5 * Double(w) + Double(h); x = 0; y = Int(d) }
            else { d -= 1.5 * Double(w) + 2 * Double(h); x = Int(d); y = h - 1 }
            line += String(min(9, a(x, y) * 10 / 256))
            if i % 6 == 5 { line += " " }
        }
        print(String(format: "  t=%.2f  ", t) + line)
    }

    /// Накладываем свечение (premultiplied) на однотонный фон — как это делает система.
    static func composite(_ tex: MTLTexture, _ w: Int, _ h: Int, _ bg: (Double, Double, Double)) -> CGImage {
        // кадр 8 бит BGRA (premultiplied) — ровно то, что получает система; дизеринг уже внутри
        var src = [UInt8](repeating: 0, count: w * h * 4)
        src.withUnsafeMutableBytes { tex.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        var px = [UInt8](repeating: 255, count: w * h * 4)
        let bgv = [bg.0, bg.1, bg.2]
        for i in 0..<(w * h) {
            let a = Double(src[i * 4 + 3]) / 255
            let rgb = [src[i * 4 + 2], src[i * 4 + 1], src[i * 4]]
            for c in 0..<3 {
                let v = Double(rgb[c]) + bgv[c] * (1 - a)
                px[i * 4 + c] = UInt8(max(0, min(255, v.rounded())))
            }
        }
        let data = Data(px) as CFData
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// Окно настроек в картинку (без стекла — только раскладка и тексты).
    static func renderSettings() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let view = SettingsView(engine: Engine(headless: true)).content.background(Color(white: 0.12))
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("settings.png"))
        print("ok settings \(size)")
    }

    static func save(_ img: CGImage, _ name: String) {
        let rep = NSBitmapImageRep(cgImage: img)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(name).png"))
    }
}
