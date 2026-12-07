// EdgeGlow — мягкое свечение по краям экрана Mac на системные события.
// Сборка: ./build.sh

import AppKit
import SwiftUI
import Combine
import IOKit.ps
import IOBluetooth
import ServiceManagement
import ScreenCaptureKit

// MARK: - Математика и цвета

typealias RGB = (r: Double, g: Double, b: Double)
@inline(__always) func clamp(_ v: Double) -> Double { max(0, min(1, v)) }
func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = clamp((x - a) / (b - a)); return t * t * (3 - 2 * t)
}

struct Palette { var a: RGB; var b: RGB }

enum Pal {
    static let red    = Palette(a: (255, 59, 48),   b: (255, 95, 140))
    static let green  = Palette(a: (52, 199, 89),   b: (90, 230, 200))
    static let blue   = Palette(a: (70, 150, 255),  b: (150, 120, 255))
    static let grey   = Palette(a: (140, 160, 190), b: (180, 190, 215))
    static let orange = Palette(a: (255, 149, 0),   b: (255, 96, 60))
    static let silver = Palette(a: (235, 238, 245), b: (170, 190, 220))
    static let indigo = Palette(a: (94, 92, 230),   b: (150, 100, 235))
    static let dawn   = Palette(a: (255, 205, 140), b: (255, 165, 130))
}

// MARK: - Настройки (сохраняются между запусками)

enum EventGroup: String, CaseIterable { case battery, charging, airpods, heat, focus }

final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    static let defaults: [String: Any] = [
        "brightness": 0.34, "autoBrightness": true, "thickness": 3.0, "wave": 0.17, "topDim": 0.5,
        "smoothness": 0.4, "speed": 1.0, "pulse": true,
        "on.battery": true, "on.charging": true, "on.airpods": true, "on.heat": true, "on.focus": true,
    ]

    @Published var brightness: Double     { didSet { d.set(brightness, forKey: "brightness") } }
    @Published var autoBrightness: Bool   { didSet { d.set(autoBrightness, forKey: "autoBrightness") } }
    @Published var thickness: Double      { didSet { d.set(thickness, forKey: "thickness") } }
    @Published var wave: Double           { didSet { d.set(wave, forKey: "wave") } }
    @Published var topDim: Double         { didSet { d.set(topDim, forKey: "topDim") } }
    @Published var smoothness: Double     { didSet { d.set(smoothness, forKey: "smoothness") } }
    @Published var speed: Double          { didSet { d.set(speed, forKey: "speed") } }
    @Published var pulse: Bool            { didSet { d.set(pulse, forKey: "pulse") } }
    @Published var onBattery: Bool        { didSet { d.set(onBattery, forKey: "on.battery") } }
    @Published var onCharging: Bool       { didSet { d.set(onCharging, forKey: "on.charging") } }
    @Published var onAirPods: Bool        { didSet { d.set(onAirPods, forKey: "on.airpods") } }
    @Published var onHeat: Bool           { didSet { d.set(onHeat, forKey: "on.heat") } }
    @Published var onFocus: Bool          { didSet { d.set(onFocus, forKey: "on.focus") } }

    private init() {
        let d = UserDefaults.standard      // локальная копия: self ещё не готов
        d.register(defaults: Settings.defaults)
        brightness = d.double(forKey: "brightness")
        autoBrightness = d.bool(forKey: "autoBrightness")
        thickness = d.double(forKey: "thickness")
        wave = d.double(forKey: "wave")
        topDim = d.double(forKey: "topDim")
        smoothness = d.double(forKey: "smoothness")
        speed = d.double(forKey: "speed")
        pulse = d.bool(forKey: "pulse")
        onBattery = d.bool(forKey: "on.battery")
        onCharging = d.bool(forKey: "on.charging")
        onAirPods = d.bool(forKey: "on.airpods")
        onHeat = d.bool(forKey: "on.heat")
        onFocus = d.bool(forKey: "on.focus")
    }

    func isOn(_ g: EventGroup) -> Bool {
        switch g {
        case .battery: return onBattery
        case .charging: return onCharging
        case .airpods: return onAirPods
        case .heat: return onHeat
        case .focus: return onFocus
        }
    }

    /// Время мягкого появления, секунды.
    var fadeIn: Double { 0.12 + smoothness * 0.8 }

    func reset() {
        let s = Settings.defaults
        brightness = s["brightness"] as! Double; autoBrightness = s["autoBrightness"] as! Bool
        thickness = s["thickness"] as! Double; wave = s["wave"] as! Double; topDim = s["topDim"] as! Double
        smoothness = s["smoothness"] as! Double; speed = s["speed"] as! Double; pulse = s["pulse"] as! Bool
        onBattery = true; onCharging = true; onAirPods = true; onHeat = true; onFocus = true
    }
}

let cornerPt = 12.0
let lightBoost = 1.6     // насколько усиливать свечение на светлом фоне (авто-яркость)
let darkDim = 0.7        // и насколько приглушать на тёмном

// MARK: - Эффекты

struct Effect {
    var id: String
    var title: String
    var group: EventGroup
    var amp: Double
    var duration: Double
    var pulses = 1                                        // мягкие «вдохи» после появления
    var loop: (keys: [Double], times: [Double])? = nil    // повторяющийся эффект
    var pal: Palette
    var from: Palette? = nil                              // цвет, из которого перетекаем
    var flow = 1.0                                        // скорость «жидкости» и переливов
}

enum Effects {
    static let battery15 = Effect(id: "b15", title: "Батарея 15%", group: .battery, amp: 0.85, duration: 3, pal: Pal.red)
    static let battery10 = Effect(id: "b10", title: "Батарея 10%", group: .battery, amp: 1, duration: 3, pulses: 2, pal: Pal.red)
    static let battery5 = Effect(id: "b5", title: "Батарея 5%", group: .battery, amp: 1, duration: 1.9, pulses: 0,
                                 loop: ([0.35, 1, 0.35, 0.35], [0, 0.29, 0.6, 1]), pal: Pal.red)
    static func charging(fromLow: Bool) -> Effect {
        Effect(id: "chg", title: "Зарядка подключена", group: .charging, amp: 0.9, duration: 3,
               pal: Pal.green, from: fromLow ? Pal.red : nil)
    }
    static let unplugged  = Effect(id: "unplug", title: "Зарядка отключена", group: .charging, amp: 0.6, duration: 2.6, pulses: 0, pal: Pal.silver)
    static let airpodsOn  = Effect(id: "apOn", title: "AirPods подключены", group: .airpods, amp: 0.9, duration: 3, pal: Pal.blue)
    static let airpodsOff = Effect(id: "apOff", title: "AirPods отключены", group: .airpods, amp: 0.6, duration: 2.6, pulses: 0, pal: Pal.grey)
    static let hot = Effect(id: "hot", title: "Нагрев", group: .heat, amp: 0.8, duration: 5.2, pulses: 0,
                            loop: ([0.85, 1, 0.85], [0, 0.5, 1]), pal: Pal.orange, flow: 0.6)
    static func cool(from heat: Palette) -> Effect {
        Effect(id: "cool", title: "Остыл", group: .heat, amp: 0.8, duration: 2.8, pulses: 0, pal: Pal.blue, from: heat, flow: 0.9)
    }
    static let focusOn  = Effect(id: "focusOn", title: "Фокусирование включено", group: .focus, amp: 0.75, duration: 3.4,
                                 pal: Pal.indigo, flow: 0.7)
    static let focusOff = Effect(id: "focusOff", title: "Фокусирование выключено", group: .focus, amp: 0.7, duration: 3, pulses: 0,
                                 pal: Pal.dawn, from: Pal.indigo, flow: 0.8)

    static let demo: [Effect] = [battery15, battery10, battery5, charging(fromLow: true), unplugged,
                                 airpodsOn, airpodsOff, hot, cool(from: Pal.orange), focusOn, focusOff]

    static func preview(_ g: EventGroup) -> Effect {
        switch g {
        case .battery: return battery15
        case .charging: return charging(fromLow: true)
        case .airpods: return airpodsOn
        case .heat: return hot
        case .focus: return focusOn
        }
    }
}

// MARK: - Маски (считаются заранее, 16 бит на канал, с дизерингом)

struct MaskParams: Equatable {
    var size: CGSize, notch: CGRect?, thickness: Double, wave: Double, topDim: Double, brightness: Double
}

final class Masks {
    let W: Int, H: Int
    private var idx: [Int] = []
    private var dist: [Double] = [], ang: [Double] = [], wt: [Double] = []
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private let topDim: Double, brightness: Double

    init(size: CGSize, notch: CGRect?, cut: Double, topDim: Double, brightness: Double) {
        W = max(1, Int(size.width.rounded())); H = max(1, Int(size.height.rounded()))
        self.topDim = topDim; self.brightness = brightness
        var nx0 = 0.0, nx1 = 0.0, nh = 0.0
        let hasNotch = notch.map { $0.width > 0 && $0.height > 0 } ?? false
        if let n = notch, hasNotch { nx0 = Double(n.minX); nx1 = Double(n.maxX); nh = Double(n.height) }
        let fw = Double(W), fh = Double(H)
        for y in 0..<H {
            let Y = Double(y) + 0.5
            let dy = min(Y, fh - Y)
            if dy >= cut && !(hasNotch && Y < nh + cut) {
                for x in 0..<W where Double(x) < cut || Double(x) > fw - cut - 1 {
                    add(x, y, Y, dy, fw, fh, cut, hasNotch, nx0, nx1, nh)
                }
                continue
            }
            for x in 0..<W { add(x, y, Y, dy, fw, fh, cut, hasNotch, nx0, nx1, nh) }
        }
    }

    private func add(_ x: Int, _ y: Int, _ Y: Double, _ dy: Double, _ fw: Double, _ fh: Double,
                     _ cut: Double, _ hasNotch: Bool, _ nx0: Double, _ nx1: Double, _ nh: Double) {
        let X = Double(x) + 0.5
        let dx = min(X, fw - X)
        let R = cornerPt
        var d = (dx < R && dy < R) ? max(0, R - hypot(R - dx, R - dy)) : min(dx, dy)
        if hasNotch {
            if X > nx0 && X < nx1 && Y < nh { d = 0 }      // под вырезом всё равно не видно — без «дыр» рядом
            let ex = max(nx0 - X, 0, X - nx1), ey = max(Y - nh, 0)
            d = min(d, hypot(ex, ey))
        }
        guard d < cut else { return }
        idx.append(y * W + x)
        dist.append(d)
        ang.append(2 * Double.pi * (atan2((Y - fh / 2) / fh, (X - fw / 2) / fw) / (2 * .pi) + 0.5))
        let top = hasNotch ? nh : 0
        wt.append(1 - topDim * (1 - smooth(top + cut * 0.2, top + cut * 1.8, Y)))
    }

    func image(_ f: (Double, Double) -> Double) -> CGImage {
        var buf = [UInt16](repeating: 0, count: W * H * 4)
        var seed: UInt32 = 0x9E3779B9
        let dither = 1.5 / 255 / max(0.15, brightness)
        buf.withUnsafeMutableBufferPointer { b in
            for i in 0..<idx.count {
                seed = seed &* 1664525 &+ 1013904223
                let r1 = Double(seed >> 8) / 16777216.0
                seed = seed &* 1664525 &+ 1013904223
                let r2 = Double(seed >> 8) / 16777216.0
                let a = clamp(f(dist[i], ang[i]) * wt[i])
                let v = a > 0.0005 ? clamp(a + (r1 + r2 - 1) * dither) : 0
                let q = UInt16(v * 65535)
                let j = idx[i] * 4
                b[j] = q; b[j + 1] = q; b[j + 2] = q; b[j + 3] = q
            }
        }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        return CGImage(width: W, height: H, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: W * 8,
                       space: space, bitmapInfo: info, provider: CGDataProvider(data: data as CFData)!,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// Тонкая база и три формы «жидкой» волны.
    static func build(_ p: MaskParams) -> (thin: CGImage, waves: [CGImage]) {
        let T = p.thickness * Double(p.size.width) / 320      // 1 единица превью = ширина / 320
        let cut = T * 5
        let m = Masks(size: p.size, notch: p.notch, cut: cut, topDim: p.topDim, brightness: p.brightness)
        let fade = { (d: Double) in 1 - smooth(cut * 0.6, cut, d) }
        func ring(_ phase: Double) -> CGImage {
            m.image { d, a in
                let w = 0.5 * sin(3 * a + 1.1 * phase) + 0.35 * sin(5 * a - 0.8 * phase + 1) + 0.25 * sin(2 * a + 0.45 * phase + 2)
                let Tk = T * (1 + p.wave * w)
                return exp(-pow(d / (1.5 * Tk), 1.6)) * fade(d)
            }
        }
        let thin = m.image { d, _ in exp(-pow(d / (0.8 * T), 1.6)) * fade(d) }
        return (thin, [ring(0), ring(2.4), ring(4.8)])
    }
}

// MARK: - Яркость фона под краями экрана

/// Раз в пару секунд — крошечный снимок экрана (160 px), меряем яркость у краёв.
/// Нужен доступ «Запись экрана»; без него свечение работает в обычном режиме.
final class Backdrop {
    private(set) var light: Double = 0
    private var busy = false

    func start() {
        if Settings.shared.autoBrightness && !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        sample()
        Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in self?.sample() }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.sample() }
            }
        }
    }

    func sample() {
        guard Settings.shared.autoBrightness, !busy, CGPreflightScreenCaptureAccess() else { return }
        guard #available(macOS 14, *) else { return }
        busy = true
        Task {
            defer { DispatchQueue.main.async { self.busy = false } }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { return }
                let pid = ProcessInfo.processInfo.processIdentifier
                let mine = content.windows.filter { $0.owningApplication?.processID == pid }
                let filter = SCContentFilter(display: display, excludingWindows: mine)
                let cfg = SCStreamConfiguration()
                cfg.width = 160
                cfg.height = max(1, Int(160 * Double(display.height) / Double(max(1, display.width))))
                cfg.showsCursor = false
                let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                let l = Backdrop.edgeLuma(img)
                DispatchQueue.main.async { self.light = smooth(0.35, 0.75, l) }
            } catch { }
        }
    }

    static func edgeLuma(_ img: CGImage) -> Double {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let band = max(2, w / 14)
        var sum = 0.0, n = 0.0
        for y in 0..<h {
            for x in 0..<w {
                guard min(x, w - 1 - x, y, h - 1 - y) < band else { continue }
                let i = (y * w + x) * 4
                sum += (0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])) / 255
                n += 1
            }
        }
        return n > 0 ? sum / n : 0
    }
}

// MARK: - Окно и слои (вся анимация играется в Core Animation)

final class Overlay {
    private var win: NSWindow!
    private let outer = CALayer()             // общая яркость
    private let inner = CALayer()             // огибающая события
    private let color = CAGradientLayer()     // цвет: два оттенка по кругу
    private let maskRoot = CALayer()
    private let thin = CALayer()
    private let waveGroup = CALayer()
    private let waves = [CALayer(), CALayer(), CALayer()]
    private var params: MaskParams?
    private var buildToken = 0
    private var bag = Set<AnyCancellable>()

    init() {
        rebuild()
        Settings.shared.objectWillChange
            .debounce(for: .milliseconds(90), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &bag)
    }

    private func all() -> [CALayer] { [outer, inner, color, maskRoot, thin, waveGroup] + waves }

    func rebuild() {
        guard let screen = NSScreen.screens.first else { return }   // основной экран (с меню)
        let frame = screen.frame
        if win == nil {
            win = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.ignoresMouseEvents = true
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            win.sharingType = .none
            win.isReleasedWhenClosed = false
            win.animationBehavior = .none
            win.depthLimit = .sixtyfourBitRGB
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.win.orderFrontRegardless()
            }
            let v = NSView(frame: NSRect(origin: .zero, size: frame.size))
            v.autoresizingMask = [.width, .height]
            v.wantsLayer = true
            v.layer?.addSublayer(outer)
            outer.addSublayer(inner)
            inner.addSublayer(color)
            color.type = .conic
            color.startPoint = CGPoint(x: 0.5, y: 0.5)
            color.endPoint = CGPoint(x: 0.5, y: 0)
            color.mask = maskRoot
            maskRoot.addSublayer(thin)
            maskRoot.addSublayer(waveGroup)
            waves.forEach { waveGroup.addSublayer($0) }
            for l in all() {
                l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "colors": NSNull()]
                l.contentsGravity = .resize
                l.magnificationFilter = .linear
            }
            inner.opacity = 0
            win.contentView = v
            win.orderFrontRegardless()
        }
        win.setFrame(frame, display: false)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in all() { l.frame = CGRect(origin: .zero, size: frame.size) }
        CATransaction.commit()

        var notch: CGRect? = nil
        if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            notch = CGRect(x: l.maxX - frame.minX, y: 0, width: r.minX - l.maxX, height: screen.safeAreaInsets.top)
        }
        let s = Settings.shared
        let p = MaskParams(size: frame.size, notch: notch, thickness: s.thickness, wave: s.wave, topDim: s.topDim, brightness: s.brightness)
        guard p != params else { return }
        params = p
        buildToken += 1
        let token = buildToken
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let m = Masks.build(p)
            DispatchQueue.main.async {
                guard let self, self.buildToken == token else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.thin.contents = m.thin
                for (l, img) in zip(self.waves, m.waves) { l.contents = img }
                CATransaction.commit()
            }
        }
    }

    private func cg(_ c: RGB) -> CGColor { CGColor(srgbRed: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: 1) }
    private var deepen = 0.0
    private func colors(_ p: Palette, swap: Bool = false) -> [CGColor] {
        let k = 1 - 0.35 * deepen          // на светлом фоне цвет плотнее и глубже
        let pa: RGB = (p.a.r * k, p.a.g * k, p.a.b * k), pb: RGB = (p.b.r * k, p.b.g * k, p.b.b * k)
        let a = cg(swap ? pb : pa), b = cg(swap ? pa : pb)
        return [a, b, a, b, a]
    }

    /// Огибающая: мягкое появление, лёгкие «вдохи», плавное исчезновение.
    private func envelope(_ fx: Effect, duration D: Double) -> (keys: [Double], times: [Double]) {
        let s = Settings.shared
        let tIn = min(0.4, s.fadeIn / D)
        var k = [0.0, 1.0], t = [0.0, tIn]
        let pulses = s.pulse ? fx.pulses : 0
        let end = 0.62
        if pulses > 0 {
            let span = (end - tIn) / Double(pulses)
            for i in 0..<pulses {
                let b = tIn + span * Double(i)
                k += [0.78, 1]; t += [b + span * 0.5, b + span]
            }
        } else { k.append(1); t.append(max(tIn + 0.05, end - 0.1)) }
        k.append(0); t.append(1)
        return (k, t)
    }

    func run(_ fx: Effect, reduceMotion: Bool, light rawLight: Double) {
        let s = Settings.shared
        let light = s.autoBrightness ? rawLight : 0
        let auto = s.autoBrightness
        let now = CACurrentMediaTime()
        let speed = max(0.25, s.speed)
        let D = fx.duration / speed
        CATransaction.begin(); CATransaction.setDisableActions(true)
        all().forEach { $0.removeAllAnimations() }
        deepen = light
        let amp = amplitude(fx, light: rawLight)
        _ = auto
        outer.opacity = amp
        inner.opacity = 0
        color.colors = colors(fx.pal)

        let env = CAKeyframeAnimation(keyPath: "opacity")
        let soft = CAMediaTimingFunction(name: .easeInEaseOut)
        if let loop = fx.loop {
            env.values = loop.keys
            env.keyTimes = loop.times.map { NSNumber(value: $0) }
            env.timingFunctions = Array(repeating: soft, count: loop.keys.count - 1)
            env.duration = D
            env.repeatCount = .infinity
            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = 0; fadeIn.toValue = amp; fadeIn.duration = s.fadeIn + 0.2
            fadeIn.timingFunction = soft
            outer.add(fadeIn, forKey: "fadeIn")
        } else {
            let e = envelope(fx, duration: D)
            env.values = e.keys
            env.keyTimes = e.times.map { NSNumber(value: $0) }
            // первый отрезок: виден с первого кадра, но плавный; плавность задаёт его длину
            let quick = CAMediaTimingFunction(controlPoints: 0.2, 0.55, 0.3, 1)
            env.timingFunctions = (1..<e.keys.count).map { $0 == 1 ? quick : soft }
            env.duration = D
            env.fillMode = .forwards; env.isRemovedOnCompletion = false
        }
        inner.add(env, forKey: "env")

        waveGroup.opacity = 1
        if fx.loop == nil {
            let grow = CAKeyframeAnimation(keyPath: "opacity")
            let tIn = min(0.45, s.fadeIn * 1.3 / D)
            grow.values = [0, 1, 1, 0.5]
            grow.keyTimes = [0, NSNumber(value: tIn), 0.6, 1]
            grow.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.25, 0.5, 0.35, 1), CAMediaTimingFunction(name: .linear), soft]
            grow.duration = D
            grow.fillMode = .forwards; grow.isRemovedOnCompletion = false
            waveGroup.add(grow, forKey: "grow")
        }

        if reduceMotion {
            waves[0].opacity = 1; waves[1].opacity = 0; waves[2].opacity = 0
        } else {
            let period = 4.5 / (fx.flow * speed)
            for (k, l) in waves.enumerated() {
                l.opacity = 0
                let a = CAKeyframeAnimation(keyPath: "opacity")
                a.values = [0, 1, 0]
                a.keyTimes = [0, 0.5, 1]
                a.timingFunctions = [soft, soft]
                a.duration = period
                a.repeatCount = .infinity
                a.beginTime = now
                a.timeOffset = Double(k) * period / 3
                l.add(a, forKey: "liquid")
            }
        }

        var shimmerStart = now
        if let from = fx.from {
            let t = CABasicAnimation(keyPath: "colors")
            t.fromValue = colors(from); t.toValue = colors(fx.pal)
            t.duration = 0.9 / speed
            t.timingFunction = soft
            color.add(t, forKey: "transition")
            shimmerStart = now + t.duration
        }
        let sh = CABasicAnimation(keyPath: "colors")
        sh.fromValue = colors(fx.pal); sh.toValue = colors(fx.pal, swap: true)
        sh.duration = 3.5 / (fx.flow * speed)
        sh.autoreverses = true
        sh.repeatCount = .infinity
        sh.beginTime = shimmerStart
        sh.timingFunction = soft
        color.add(sh, forKey: "shimmer")
        CATransaction.commit()
    }

    func amplitude(_ fx: Effect, light rawLight: Double) -> Float {
        let s = Settings.shared
        let light = s.autoBrightness ? rawLight : 0
        let factor = s.autoBrightness ? (darkDim + (1 + lightBoost - darkDim) * light) : 1
        return Float(min(1, s.brightness * fx.amp * factor))
    }

    /// Живое обновление яркости и цвета без перезапуска анимации (для предпросмотра).
    func update(_ fx: Effect, light rawLight: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        outer.removeAnimation(forKey: "fadeIn")
        outer.opacity = amplitude(fx, light: rawLight)
        deepen = Settings.shared.autoBrightness ? rawLight : 0
        color.colors = colors(fx.pal)
        CATransaction.commit()
    }

    func fadeOut(_ seconds: Double) {
        let cur = outer.presentation()?.opacity ?? outer.opacity
        CATransaction.begin(); CATransaction.setDisableActions(true)
        outer.removeAnimation(forKey: "fadeIn")
        let f = CABasicAnimation(keyPath: "opacity")
        f.fromValue = cur; f.toValue = 0; f.duration = seconds
        f.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        outer.opacity = 0
        outer.add(f, forKey: "fadeOut")
        CATransaction.commit()
    }

    func stop() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        all().forEach { $0.removeAllAnimations() }
        inner.opacity = 0
        CATransaction.commit()
    }
}

// MARK: - Проигрыватель

final class Engine {
    let overlay = Overlay()
    let backdrop = Backdrop()
    private var token = 0
    private var busy = false
    private var persistent: Effect?
    var persistentID: String? { persistent?.id }

    private var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Разовое событие. force — показать даже если группа выключена (превью).
    func play(_ fx: Effect, force: Bool = false, seconds: Double = 5) {
        guard force || Settings.shared.isOn(fx.group) else { return }
        previewing = false
        token += 1
        let t = token
        busy = true
        overlay.run(fx, reduceMotion: reduce, light: backdrop.light)
        let length = fx.loop != nil ? seconds : fx.duration / max(0.25, Settings.shared.speed)
        DispatchQueue.main.asyncAfter(deadline: .now() + length) { [weak self] in
            guard let self, self.token == t else { return }
            if fx.loop != nil {
                self.overlay.fadeOut(0.6)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, self.token == t else { return }
                    self.busy = false; self.idle()
                }
            } else {
                self.busy = false; self.idle()
            }
        }
    }

    func setPersistent(_ fx: Effect?) {
        if fx?.id == persistent?.id { return }
        let had = persistent != nil
        persistent = fx
        guard !busy else { return }
        if fx == nil && had {
            token += 1
            let t = token
            overlay.fadeOut(0.6)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.token == t else { return }
                self.overlay.stop()
            }
        } else { idle() }
    }

    // MARK: Предпросмотр в настройках
    static let steady = Effect(id: "preview", title: "Предпросмотр", group: .airpods, amp: 0.9, duration: 4, pulses: 0,
                               loop: ([1, 1], [0, 1]), pal: Pal.blue, flow: 0.8)
    private var previewing = false

    /// Ровное свечение, пока двигаешь ползунок.
    func beginPreview() {
        token += 1
        busy = true
        if !previewing {
            previewing = true
            overlay.run(Engine.steady, reduceMotion: reduce, light: backdrop.light)
        }
    }

    func updatePreview() {
        guard previewing else { return }
        overlay.update(Engine.steady, light: backdrop.light)
    }

    /// Отпустил ползунок — чуть держим и плавно гасим.
    func endPreview() {
        token += 1
        let t = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.token == t else { return }
            self.overlay.fadeOut(0.6)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.token == t else { return }
                self.previewing = false
                self.busy = false; self.idle()
            }
        }
    }

    func flashPreview() { beginPreview(); updatePreview(); endPreview() }

    private func idle() {
        if let p = persistent { overlay.run(p, reduceMotion: reduce, light: backdrop.light) } else { overlay.stop() }
    }
}

// MARK: - Источники событий

final class Battery {
    private(set) var onAC = true
    private(set) var percent = 100
    private var started = false
    var onChange: ((_ sourceChanged: Bool) -> Void)?

    func start() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            Unmanaged<Battery>.fromOpaque(ctx!).takeUnretainedValue().poll()
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }
        poll()
    }

    func poll() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return }
        let type: String = IOPSGetProvidingPowerSourceType(blob).map { $0.takeUnretainedValue() as String } ?? "AC Power"
        let ac = type == "AC Power"
        var pct = percent
        if let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                if let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                   let cur = desc["Current Capacity"] as? Int, let mx = desc["Max Capacity"] as? Int, mx > 0 {
                    pct = cur * 100 / mx
                }
            }
        }
        let changed = started && ac != onAC
        onAC = ac; percent = pct; started = true
        onChange?(changed)
    }
}

/// Bluetooth-аудио: AirPods и другие наушники.
final class BTWatcher: NSObject {
    var onChange: ((Bool) -> Void)?
    private var note: IOBluetoothUserNotification?
    private let started = Date()

    func start() {
        note = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
    }
    @objc func connected(_ n: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard device.deviceClassMajor == 0x04 else { return }   // класс «аудио»
        device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
        if Date().timeIntervalSince(started) > 3 { onChange?(true) }
    }
    @objc func disconnected(_ n: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        onChange?(false)
    }
}

/// Фокусирование (в т.ч. «Сон», «Не беспокоить»). Публичного API нет, поэтому читаем
/// системный файл активных режимов. Для чтения нужен «Полный доступ к диску».
final class FocusWatcher: ObservableObject {
    @Published private(set) var accessible = true
    var onChange: ((Bool) -> Void)?
    private var last: Bool?
    private var lastStamp: Date?
    private let path = (NSHomeDirectory() as NSString).appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")

    func start() {
        poll()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(t, forMode: .common)
    }

    func poll() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let stamp = attrs?[.modificationDate] as? Date
        if stamp != nil && stamp == lastStamp { return }
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if accessible { accessible = false }
            return
        }
        lastStamp = stamp
        if !accessible { accessible = true }
        let first = (json["data"] as? [[String: Any]])?.first
        let records = first?["storeAssertionRecords"] as? [Any] ?? []
        let on = !records.isEmpty
        if let l = last, l != on { onChange?(on) }
        last = on
    }
}

// MARK: - Окно настроек (Liquid Glass на macOS 26, матовое стекло на старых)

struct GlassCard: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.padding(14).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }
    private func fallback(_ c: Content) -> some View {
        c.padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
    }
}

struct WindowGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct SliderRow: View {
    let title: String
    let icon: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: (Double) -> String
    var onEdit: (Bool) -> Void = { _ in }
    var onValue: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(title, systemImage: icon).font(.system(size: 13, weight: .medium))
                Spacer()
                Text(label(value)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, onEditingChanged: onEdit).controlSize(.small)
                .onChange(of: value) { _ in onValue() }
        }
    }
}

struct EventRow: View {
    let title: String
    let icon: String
    let tint: Color
    @Binding var on: Bool
    let preview: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.16), in: Circle())
            Text(title).font(.system(size: 13))
            Spacer()
            Button(action: preview) {
                Image(systemName: "play.fill").font(.system(size: 10, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Показать анимацию")
            Toggle("", isOn: $on).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var s = Settings.shared
    @ObservedObject var focus: FocusWatcher
    let engine: Engine
    @State var login = SMAppService.mainApp.status == .enabled

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    private func card<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(GlassCard())
    }

    /// Ползунок свечения: пока держишь — горит ровное свечение и меняется вживую.
    private func glow(_ title: String, _ icon: String, _ v: Binding<Double>, _ r: ClosedRange<Double>,
                      _ label: @escaping (Double) -> String) -> some View {
        SliderRow(title: title, icon: icon, value: v, range: r, label: label,
                  onEdit: { e in e ? engine.beginPreview() : engine.endPreview() },
                  onValue: { engine.updatePreview() })
    }

    /// Ползунок движения: отпустил — проигрывается анимация с новыми значениями.
    private func motion(_ title: String, _ icon: String, _ v: Binding<Double>, _ r: ClosedRange<Double>,
                        _ label: @escaping (Double) -> String) -> some View {
        SliderRow(title: title, icon: icon, value: v, range: r, label: label,
                  onEdit: { e in if !e { engine.play(Effects.airpodsOn, force: true) } })
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) { content }
            .background(WindowGlass().ignoresSafeArea())
    }

    var content: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [Color(red: 0.35, green: 0.55, blue: 1), Color(red: 0.6, green: 0.4, blue: 1)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "sparkles").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                }
                .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("EdgeGlow").font(.system(size: 16, weight: .semibold))
                    Text("Мягкий свет по краям экрана").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.top, 30)

            card("Свечение") {
                Toggle(isOn: $s.autoBrightness) {
                    Label("Авто-яркость по фону", systemImage: "circle.lefthalf.filled").font(.system(size: 13, weight: .medium))
                }
                .toggleStyle(.switch).controlSize(.small)
                .onChange(of: s.autoBrightness) { _ in engine.flashPreview() }
                glow(s.autoBrightness ? "Базовая яркость" : "Яркость", "sun.max", $s.brightness, 0.1...1, pct)
                glow("Толщина", "square.dashed", $s.thickness, 1.5...6, { String(format: "%.1f", $0) })
                glow("Волна", "water.waves", $s.wave, 0...0.5, pct)
                glow("Яркость сверху", "menubar.rectangle",
                     Binding(get: { 1 - s.topDim }, set: { s.topDim = 1 - $0 }), 0...1, pct)
            }

            card("Движение") {
                motion("Плавность появления", "wind", $s.smoothness, 0...1, pct)
                motion("Скорость", "hare", $s.speed, 0.5...2, { String(format: "×%.1f", $0) })
                Toggle(isOn: $s.pulse) {
                    Label("Мягкий пульс", systemImage: "heart").font(.system(size: 13, weight: .medium))
                }
                .toggleStyle(.switch).controlSize(.small)
                .onChange(of: s.pulse) { _ in engine.play(Effects.airpodsOn, force: true) }
            }

            card("События") {
                EventRow(title: "Низкий заряд", icon: "battery.25", tint: .red, on: $s.onBattery) { play(.battery) }
                EventRow(title: "Зарядка", icon: "bolt.fill", tint: .green, on: $s.onCharging) { play(.charging) }
                EventRow(title: "AirPods", icon: "airpods", tint: .blue, on: $s.onAirPods) { play(.airpods) }
                EventRow(title: "Перегрев", icon: "thermometer.medium", tint: .orange, on: $s.onHeat) { play(.heat) }
                EventRow(title: "Фокусирование", icon: "moon.fill", tint: .indigo, on: $s.onFocus) { play(.focus) }
                if !focus.accessible {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary).font(.system(size: 11))
                        Text("Чтобы видеть Фокусирование, дай EdgeGlow «Полный доступ к диску» и перезапусти его.")
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Открыть") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            HStack {
                Toggle("Запускать при входе", isOn: $login)
                    .toggleStyle(.switch).controlSize(.small).font(.system(size: 13))
                    .onChange(of: login) { v in
                        do {
                            if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch { NSLog("EdgeGlow login item: \(error)") }
                    }
                Spacer()
                Button("Сбросить") { s.reset() }.controlSize(.small)
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .frame(width: 370)
    }

    private func play(_ g: EventGroup) {
        engine.play(Effects.preview(g), force: true, seconds: 4)
    }
}

final class SettingsWindow {
    private var win: NSWindow?

    func show(engine: Engine, focus: FocusWatcher) {
        if win == nil {
            let view = SettingsView(focus: focus, engine: engine)
            // меряем естественную высоту содержимого без прокрутки
            let ideal = NSHostingView(rootView: view.content).fittingSize
            let host = NSHostingView(rootView: view)
            let screen = NSScreen.main ?? NSScreen.screens[0]
            let vis = screen.visibleFrame                       // без строки меню и Dock
            let w = ideal.width
            let h = min(ideal.height, vis.height - 24)
            let win = NSWindow(contentRect: NSRect(x: vis.midX - w / 2, y: vis.minY + (vis.height - h) / 2, width: w, height: h),
                               styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isMovableByWindowBackground = false            // иначе ползунки тянут всё окно
            win.isOpaque = false
            win.backgroundColor = .clear
            win.isReleasedWhenClosed = false
            win.contentView = host
            win.contentMinSize = NSSize(width: w, height: 320)
            win.contentMaxSize = NSSize(width: w, height: ideal.height)
            self.win = win
        }
        NSApp.activate(ignoringOtherApps: true)
        win?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Приложение

final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine = Engine()
    let battery = Battery()
    let bt = BTWatcher()
    let focus = FocusWatcher()
    let settingsWindow = SettingsWindow()
    var statusItem: NSStatusItem!
    var heat: Effect? = nil
    var last15: Date?, last10: Date?
    var quietUntil = Date().addingTimeInterval(3)   // тишина после запуска и пробуждения
    var activity: NSObjectProtocol?
    var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        // не даём macOS усыплять приложение (App Nap) — иначе анимации подвисают
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                         reason: "EdgeGlow animations")
        setupMenu()
        engine.backdrop.start()

        battery.onChange = { [weak self] changed in self?.batteryChanged(sourceChanged: changed) }
        battery.start()
        bt.onChange = { [weak self] on in
            guard let self, Date() > self.quietUntil else { return }
            self.engine.play(on ? Effects.airpodsOn : Effects.airpodsOff)
        }
        bt.start()
        focus.onChange = { [weak self] on in
            self?.engine.play(on ? Effects.focusOn : Effects.focusOff)
        }
        focus.start()

        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.thermalChanged()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.engine.overlay.rebuild()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.quietUntil = Date().addingTimeInterval(6)
        }
        // переключатели событий в настройках сразу влияют на постоянные эффекты
        Settings.shared.objectWillChange
            .debounce(for: .milliseconds(100), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refreshPersistent() }
            .store(in: &bag)
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.battery.poll() }
        thermalChanged()
    }

    func batteryChanged(sourceChanged: Bool) {
        if sourceChanged {
            engine.play(battery.onAC ? Effects.charging(fromLow: battery.percent <= 15) : Effects.unplugged)
        }
        if battery.onAC {
            last15 = nil; last10 = nil
        } else {
            let p = battery.percent, now = Date()
            if p > 5 && p <= 10, last10.map({ now.timeIntervalSince($0) > 120 }) ?? true {
                last10 = now; engine.play(Effects.battery10)
            } else if p > 10 && p <= 15, last15.map({ now.timeIntervalSince($0) > 300 }) ?? true {
                last15 = now; engine.play(Effects.battery15)
            }
        }
        refreshPersistent()
    }

    func thermalChanged() {
        let was = heat
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: heat = Effects.hot
        default: heat = nil
        }
        if let was, heat == nil { engine.play(Effects.cool(from: was.pal)) }
        refreshPersistent()
    }

    func refreshPersistent() {
        let s = Settings.shared
        if s.onBattery && !battery.onAC && battery.percent <= 5 { engine.setPersistent(Effects.battery5) }
        else if s.onHeat, let heat { engine.setPersistent(heat) }
        else { engine.setPersistent(nil) }
    }

    // MARK: Меню в строке меню

    func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.dashed", accessibilityDescription: "EdgeGlow")
        let menu = NSMenu()
        let settings = NSMenuItem(title: "Настройки…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let demo = NSMenuItem(title: "Показать анимацию", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (i, fx) in Effects.demo.enumerated() {
            let item = NSMenuItem(title: fx.title, action: #selector(playDemo(_:)), keyEquivalent: "")
            item.target = self; item.tag = i
            sub.addItem(item)
        }
        demo.submenu = sub
        menu.addItem(demo)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc func openSettings() { settingsWindow.show(engine: engine, focus: focus) }
    @objc func playDemo(_ sender: NSMenuItem) { engine.play(Effects.demo[sender.tag], force: true) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
