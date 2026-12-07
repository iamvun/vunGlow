// vunGlow — мягкое свечение по краям экрана Mac на системные события.
// by iamvun · MIT · Сборка: ./build.sh
//
// Работает без системных разрешений:
//  • батарея и зарядка — IOKit;
//  • AirPods и наушники — CoreAudio (смена устройства вывода звука);
//  • Фокус — ссылка vunglow://focus/on|off из автоматизации «Команд»
//    (запасной путь — файл режимов, если у приложения есть Полный доступ к диску);
//  • авто-яркость — по обоям и светлой/тёмной теме, без записи экрана.

import AppKit
import SwiftUI
import Combine
import IOKit.ps
import CoreAudio
import ServiceManagement

let appName = "vunGlow"

// MARK: - Язык интерфейса (по системе: русский или английский)

let isRussian = (Locale.preferredLanguages.first ?? "en").hasPrefix("ru")
@inline(__always) func L(_ ru: String, _ en: String) -> String { isRussian ? ru : en }

// MARK: - Журнал (~/Library/Logs/vunGlow.log) — для разбора, почему что-то не сработало

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/vunGlow.log")
    private static let q = DispatchQueue(label: "vunglow.log")
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()

    static func write(_ s: String) {
        let line = "\(fmt.string(from: Date()))  \(s)\n"
        q.async {
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 300_000 {
                let old = url.appendingPathExtension("old")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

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
    static let paleBlue = Palette(a: (150, 190, 240), b: (180, 170, 240))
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
        "focusLinked": false,
    ]
    private static let keys = ["brightness", "autoBrightness", "thickness", "wave", "topDim", "smoothness", "speed", "pulse",
                               "on.battery", "on.charging", "on.airpods", "on.heat", "on.focus"]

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
    /// Фокус уже приходил по ссылке из «Команд» — подсказку по настройке можно свернуть.
    @Published var focusLinked: Bool      { didSet { d.set(focusLinked, forKey: "focusLinked") } }

    private init() {
        let d = UserDefaults.standard      // локальная копия: self ещё не готов
        Settings.migrateFromEdgeGlow(d)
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
        focusLinked = d.bool(forKey: "focusLinked")
    }

    /// Один раз переносим настройки из старой версии (EdgeGlow, app.edgeglow).
    private static func migrateFromEdgeGlow(_ d: UserDefaults) {
        guard !d.bool(forKey: "migrated.edgeglow") else { return }
        d.set(true, forKey: "migrated.edgeglow")
        guard let old = UserDefaults(suiteName: "app.edgeglow") else { return }
        var n = 0
        for k in keys { if let v = old.object(forKey: k) { d.set(v, forKey: k); n += 1 } }
        if n > 0 { Log.write("Настройки перенесены из EdgeGlow: \(n)") }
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
let warningFloor: Float = 0.42   // предупреждения о батарее не бывают тусклее этого — их важно заметить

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
    static let battery15 = Effect(id: "b15", title: L("Батарея 15%", "Battery 15%"), group: .battery, amp: 0.85, duration: 3, pal: Pal.red)
    static let battery10 = Effect(id: "b10", title: L("Батарея 10%", "Battery 10%"), group: .battery, amp: 1, duration: 3, pulses: 2, pal: Pal.red)
    static let battery5 = Effect(id: "b5", title: L("Батарея 5%", "Battery 5%"), group: .battery, amp: 1, duration: 1.9, pulses: 0,
                                 loop: ([0.35, 1, 0.35, 0.35], [0, 0.29, 0.6, 1]), pal: Pal.red)
    static func charging(fromLow: Bool) -> Effect {
        Effect(id: "chg", title: L("Зарядка подключена", "Charging"), group: .charging, amp: 0.9, duration: 3,
               pal: Pal.green, from: fromLow ? Pal.red : nil)
    }
    static let unplugged  = Effect(id: "unplug", title: L("Зарядка отключена", "Unplugged"), group: .charging, amp: 0.6, duration: 2.6, pulses: 0, pal: Pal.silver)
    static let airpodsOn  = Effect(id: "apOn", title: L("AirPods подключены", "AirPods connected"), group: .airpods, amp: 0.9, duration: 3, pal: Pal.blue)
    static let airpodsOff = Effect(id: "apOff", title: L("AirPods отключены", "AirPods disconnected"), group: .airpods, amp: 0.6, duration: 2.6, pulses: 0, pal: Pal.grey)
    static let airpodsAway = Effect(id: "apAway", title: L("AirPods ушли на другое устройство", "AirPods moved to another device"),
                                    group: .airpods, amp: 0.6, duration: 2.6, pulses: 0, pal: Pal.paleBlue, from: Pal.blue)
    static let hot = Effect(id: "hot", title: L("Нагрев", "Overheating"), group: .heat, amp: 0.8, duration: 5.2, pulses: 0,
                            loop: ([0.85, 1, 0.85], [0, 0.5, 1]), pal: Pal.orange, flow: 0.6)
    static func cool(from heat: Palette) -> Effect {
        Effect(id: "cool", title: L("Остыл", "Cooled down"), group: .heat, amp: 0.8, duration: 2.8, pulses: 0, pal: Pal.blue, from: heat, flow: 0.9)
    }
    static let focusOn  = Effect(id: "focusOn", title: L("Фокусирование включено", "Focus on"), group: .focus, amp: 0.75, duration: 3.4,
                                 pal: Pal.indigo, flow: 0.7)
    static let focusOff = Effect(id: "focusOff", title: L("Фокусирование выключено", "Focus off"), group: .focus, amp: 0.7, duration: 3, pulses: 0,
                                 pal: Pal.dawn, from: Pal.indigo, flow: 0.8)

    static let demo: [Effect] = [battery15, battery10, battery5, charging(fromLow: true), unplugged,
                                 airpodsOn, airpodsOff, airpodsAway, hot, cool(from: Pal.orange), focusOn, focusOff]

    static func byID(_ id: String) -> Effect? { demo.first { $0.id.lowercased() == id.lowercased() } }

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
    private let space = CGColorSpace(name: CGColorSpace.linearGray)!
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
        var buf = [UInt16](repeating: 0, count: W * H * 2)      // серый + прозрачность: маске цвет не нужен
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
                let j = idx[i] * 2
                b[j] = q; b[j + 1] = q
            }
        }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        return CGImage(width: W, height: H, bitsPerComponent: 16, bitsPerPixel: 32, bytesPerRow: W * 4,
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

// MARK: - Яркость фона под краями экрана (без записи экрана)

/// Оцениваем, светло или темно у краёв экрана: по теме (светлая/тёмная — какого цвета окна)
/// и по краям обоев. Обои читаем один раз при смене картинки — снимков экрана не делаем.
final class Backdrop {
    private(set) var light: Double = 0
    private var wallURL: URL?
    private var wallLuma: Double?

    func start() {
        refresh()
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
                                                            object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.refresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    private var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Дёшево: картинку обоев перечитываем, только если она сменилась.
    func refresh() {
        guard let screen = NSScreen.screens.first else { return }
        let url = NSWorkspace.shared.desktopImageURL(for: screen)
        if url != wallURL {
            wallURL = url
            wallLuma = nil
            if let url {
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let l = Backdrop.edgeLuma(of: url)
                    DispatchQueue.main.async {
                        guard let self, self.wallURL == url else { return }
                        self.wallLuma = l
                        self.recompute()
                    }
                }
            }
        }
        recompute()
    }

    private func recompute() {
        let theme = isDark ? 0.12 : 0.85                     // окна в тёмной теме тёмные, в светлой — белые
        let wall = wallLuma ?? (isDark ? 0.2 : 0.6)
        light = smooth(0.35, 0.75, 0.6 * theme + 0.4 * wall)
    }

    static func edgeLuma(of url: URL) -> Double? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 160,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return edgeLuma(img)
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
    private var bag = Set<AnyCancellable>()

    // Маски строятся в фоне по очереди: пока строится одна, копим только самую свежую просьбу.
    private let buildQueue = DispatchQueue(label: "vunglow.masks", qos: .userInitiated)
    private var building = false
    private var pending: MaskParams?

    init() {
        rebuild()
        // Во время движения ползунка пересобираем маски примерно 15 раз в секунду (а не только после отпускания).
        Settings.shared.objectWillChange
            .throttle(for: .milliseconds(66), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.rebuild() } }   // async: значение к этому моменту уже записано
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
        if win.frame != frame { win.setFrame(frame, display: false) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in all() where l.frame.size != frame.size { l.frame = CGRect(origin: .zero, size: frame.size) }
        CATransaction.commit()

        var notch: CGRect? = nil
        if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            notch = CGRect(x: l.maxX - frame.minX, y: 0, width: r.minX - l.maxX, height: screen.safeAreaInsets.top)
        }
        let s = Settings.shared
        // яркость влияет только на силу дизеринга — округляем, чтобы ползунок яркости не пересобирал маски на каждый шаг
        let p = MaskParams(size: frame.size, notch: notch, thickness: s.thickness, wave: s.wave, topDim: s.topDim,
                           brightness: (s.brightness * 10).rounded() / 10)
        guard p != params else { return }
        params = p
        schedule(p)
    }

    private func schedule(_ p: MaskParams) {
        if building { pending = p; return }
        building = true
        buildQueue.async { [weak self] in
            let t0 = CACurrentMediaTime()
            let m = Masks.build(p)
            let ms = Int((CACurrentMediaTime() - t0) * 1000)
            DispatchQueue.main.async {
                guard let self else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.thin.contents = m.thin
                for (l, img) in zip(self.waves, m.waves) { l.contents = img }
                CATransaction.commit()
                self.building = false
                if ms > 150 { Log.write("Маски собирались долго: \(ms) мс") }
                if let next = self.pending { self.pending = nil; self.schedule(next) }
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
        let now = CACurrentMediaTime()
        let speed = max(0.25, s.speed)
        let D = fx.duration / speed
        CATransaction.begin(); CATransaction.setDisableActions(true)
        all().forEach { $0.removeAllAnimations() }
        deepen = light
        let amp = amplitude(fx, light: rawLight)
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
        var a = Float(min(1, s.brightness * fx.amp * factor))
        if fx.group == .battery && fx.id != "preview" { a = max(a, warningFloor) }   // низкий заряд должно быть видно
        return a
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
        backdrop.refresh()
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
        } else if fx != nil { idle() }
    }

    // MARK: Предпросмотр в настройках
    static let steady = Effect(id: "preview", title: "Preview", group: .airpods, amp: 0.9, duration: 4, pulses: 0,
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
    private var simulatedUntil: Date?
    private var quietSourceChange = false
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
        if let u = simulatedUntil, Date() < u { return }   // идёт проверка из меню «Отладка»
        simulatedUntil = nil
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return }
        let type: String = IOPSGetProvidingPowerSourceType(blob).map { $0.takeUnretainedValue() as String } ?? "AC Power"
        let ac = type == "AC Power"
        var pct = percent
        if let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                if let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                   desc["Type"] as? String == "InternalBattery" || desc["Type"] == nil,
                   let cur = desc["Current Capacity"] as? Int, let mx = desc["Max Capacity"] as? Int, mx > 0 {
                    pct = Int((Double(cur) * 100 / Double(mx)).rounded())
                }
            }
        }
        update(ac: ac, percent: pct)
    }

    /// Отладка: притвориться, что Mac на батарее с заданным зарядом (на 20 секунд).
    func simulate(_ pct: Int) {
        simulatedUntil = Date().addingTimeInterval(20)
        onAC = false                                   // без эффекта «зарядка отключена»
        update(ac: false, percent: pct)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20.5) { [weak self] in
            self?.quietSourceChange = true             // и без «зарядка подключена» при возврате
            self?.poll()
        }
    }

    private func update(ac: Bool, percent pct: Int) {
        let changed = started && ac != onAC && !quietSourceChange
        quietSourceChange = false
        if !started || changed || pct != percent {
            Log.write("Батарея: \(pct)% \(ac ? "от сети" : "от батареи")\(changed ? " — источник сменился" : "")")
        }
        onAC = ac; percent = pct; started = true
        onChange?(changed)
    }
}

/// AirPods и другие Bluetooth-наушники — по смене устройства вывода звука (CoreAudio, разрешений не нужно).
final class AudioWatcher {
    enum Change { case connected, disconnected, away }
    var onChange: ((Change) -> Void)?
    private var current: AudioDeviceID = 0
    private var currentIsBT = false

    func start() {
        current = AudioWatcher.defaultOutput()
        currentIsBT = AudioWatcher.isBluetooth(current)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main) { [weak self] _, _ in
            self?.outputChanged()
        }
    }

    private func outputChanged() {
        let prev = current, prevBT = currentIsBT
        let now = AudioWatcher.defaultOutput()
        guard now != prev else { return }
        current = now
        currentIsBT = AudioWatcher.isBluetooth(now)
        Log.write("Звук: вывод → «\(AudioWatcher.name(now))»\(currentIsBT ? " (Bluetooth)" : "")")
        if currentIsBT {
            onChange?(.connected)
        } else if prevBT {
            // Наушники остались в системе — звук просто ушёл (на iPhone или выбрали другой вывод).
            // Пропали из системы — их отключили или убрали в кейс.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                let still = AudioWatcher.devices().contains(prev)
                Log.write("Звук: Bluetooth-наушники \(still ? "ушли на другое устройство" : "отключены")")
                self?.onChange?(still ? .away : .disconnected)
            }
        }
    }

    private static func get(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ value: inout UInt32) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr
    }

    static func defaultOutput() -> AudioDeviceID {
        var id = AudioDeviceID(0)
        _ = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &id)
        return id
    }

    static func isBluetooth(_ id: AudioDeviceID) -> Bool {
        var t = UInt32(0)
        guard id != 0, get(id, kAudioDevicePropertyTransportType, &t) else { return false }
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    static func name(_ id: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let n = name else { return "?" }
        return n.takeRetainedValue() as String
    }

    static func devices() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }
}

/// Фокусирование (в т.ч. «Сон», «Не беспокоить»). Основной путь — ссылки vunglow://focus/on|off
/// из автоматизации «Команд» (разрешений не нужно). Запасной — системный файл активных режимов:
/// читается, только если у приложения уже есть «Полный доступ к диску».
final class FocusWatcher: ObservableObject {
    @Published private(set) var fileAccessible = false
    var onChange: ((Bool) -> Void)?
    private var last: Bool?
    private var lastStamp: Date?
    private var timer: Timer?
    private let path = (NSHomeDirectory() as NSString).appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")

    func start() {
        poll()
        schedule()
    }

    /// Есть доступ — проверяем раз в секунду (дёшево: только дата изменения файла); нет — раз в минуту.
    private func schedule() {
        timer?.invalidate()
        let t = Timer(timeInterval: fileAccessible ? 1 : 60, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = fileAccessible ? 0.3 : 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Пришло из ссылки vunglow://focus/on|off.
    func set(_ on: Bool, source: String) {
        Log.write("Фокус: \(on ? "вкл" : "выкл") (\(source))")
        if last != on { onChange?(on) }
        last = on
    }

    func poll() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let stamp = attrs?[.modificationDate] as? Date
        if stamp != nil && stamp == lastStamp { return }
        let was = fileAccessible
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if was { fileAccessible = false; schedule() }
            return
        }
        lastStamp = stamp
        if !was { fileAccessible = true; schedule() }
        let first = (json["data"] as? [[String: Any]])?.first
        let records = first?["storeAssertionRecords"] as? [Any] ?? []
        let on = !records.isEmpty
        if last == nil { last = on; return }            // первое чтение — просто запоминаем
        if last != on { set(on, source: "файл") }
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

extension View {
    /// onChange, который работает и на macOS 13, и без предупреждений на 14+.
    @ViewBuilder func onChanged<V: Equatable>(of value: V, _ action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14.0, *) {
            self.onChange(of: value) { _, v in action(v) }
        } else {
            self.onChange(of: value, perform: action)
        }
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
                .onChanged(of: value) { _ in onValue() }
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
            .help(L("Показать анимацию", "Show animation"))
            Toggle("", isOn: $on).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }
}

/// Пошаговая настройка Фокуса через «Команды» — вместо Полного доступа к диску.
struct FocusSetup: View {
    @ObservedObject var s = Settings.shared
    @State private var expanded = false
    @State private var copied: String?

    private func copy(_ url: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        copied = url
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if copied == url { copied = nil } }
    }

    private func linkRow(_ url: String) -> some View {
        HStack(spacing: 6) {
            Text(url).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            Spacer(minLength: 0)
            Button(copied == url ? L("Скопировано", "Copied") : L("Копировать", "Copy")) { copy(url) }
                .controlSize(.mini)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: s.focusLinked ? "checkmark.circle.fill" : "moon.circle")
                        .foregroundStyle(s.focusLinked ? Color.green : Color.secondary)
                    Text(s.focusLinked ? L("Фокус подключён через «Команды»", "Focus is connected via Shortcuts")
                                       : L("Как подключить Фокус (без разрешений)", "Set up Focus (no permissions needed)"))
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 180 : 0)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("1. Откройте «Команды» → «Автоматизация» → «+» → «Фокусирование».\n2. Выберите режим и «Когда включается», включите «Запускать сразу».\n3. Действие «Открыть URL» с этой ссылкой:",
                           "1. Open Shortcuts → Automation → + → Focus.\n2. Pick a Focus, choose “When Turning On” and set “Run Immediately”.\n3. Add the “Open URLs” action with this link:"))
                    linkRow("vunglow://focus/on")
                    Text(L("4. Так же для «Когда выключается»:", "4. Do the same for “When Turning Off”:"))
                    linkRow("vunglow://focus/off")
                    Text(L("Повторите для каждого режима Фокуса, которым пользуетесь.",
                           "Repeat for every Focus you use."))
                        .foregroundStyle(.secondary)
                    Button(L("Открыть «Команды»", "Open Shortcuts")) {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
                            NSWorkspace.shared.openApplication(at: url, configuration: .init())
                        }
                    }
                    .controlSize(.small)
                }
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }
}

struct SettingsView: View {
    @ObservedObject var s = Settings.shared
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
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                login = SMAppService.mainApp.status == .enabled      // могли поменять в Системных настройках
            }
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
                    Text(appName).font(.system(size: 16, weight: .semibold))
                    Text(L("Мягкий свет по краям экрана", "Soft light around your screen")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Text("by iamvun").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.top, 30)

            card(L("Свечение", "Glow")) {
                Toggle(isOn: $s.autoBrightness) {
                    Label(L("Авто-яркость по фону", "Auto brightness"), systemImage: "circle.lefthalf.filled").font(.system(size: 13, weight: .medium))
                }
                .toggleStyle(.switch).controlSize(.small)
                .onChanged(of: s.autoBrightness) { _ in engine.flashPreview() }
                glow(s.autoBrightness ? L("Базовая яркость", "Base brightness") : L("Яркость", "Brightness"), "sun.max", $s.brightness, 0.1...1, pct)
                glow(L("Толщина", "Thickness"), "square.dashed", $s.thickness, 1.5...6, { String(format: "%.1f", $0) })
                glow(L("Волна", "Wave"), "water.waves", $s.wave, 0...0.5, pct)
                glow(L("Яркость сверху", "Top edge"), "menubar.rectangle",
                     Binding(get: { 1 - s.topDim }, set: { s.topDim = 1 - $0 }), 0...1, pct)
            }

            card(L("Движение", "Motion")) {
                motion(L("Плавность появления", "Fade-in softness"), "wind", $s.smoothness, 0...1, pct)
                motion(L("Скорость", "Speed"), "hare", $s.speed, 0.5...2, { String(format: "×%.1f", $0) })
                Toggle(isOn: $s.pulse) {
                    Label(L("Мягкий пульс", "Soft pulse"), systemImage: "heart").font(.system(size: 13, weight: .medium))
                }
                .toggleStyle(.switch).controlSize(.small)
                .onChanged(of: s.pulse) { _ in engine.play(Effects.airpodsOn, force: true) }
            }

            card(L("События", "Events")) {
                EventRow(title: L("Низкий заряд", "Low battery"), icon: "battery.25", tint: .red, on: $s.onBattery) { play(.battery) }
                EventRow(title: L("Зарядка", "Charging"), icon: "bolt.fill", tint: .green, on: $s.onCharging) { play(.charging) }
                EventRow(title: "AirPods", icon: "airpods", tint: .blue, on: $s.onAirPods) { play(.airpods) }
                EventRow(title: L("Перегрев", "Overheating"), icon: "thermometer.medium", tint: .orange, on: $s.onHeat) { play(.heat) }
                EventRow(title: L("Фокусирование", "Focus"), icon: "moon.fill", tint: .indigo, on: $s.onFocus) { play(.focus) }
                FocusSetup()
            }

            HStack {
                Toggle(L("Запускать при входе", "Open at login"), isOn: $login)
                    .toggleStyle(.switch).controlSize(.small).font(.system(size: 13))
                    .onChanged(of: login) { v in
                        let enabled = SMAppService.mainApp.status == .enabled
                        guard v != enabled else { return }
                        do {
                            if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch { Log.write("Запуск при входе: \(error)") }
                    }
                Spacer()
                Button(L("Сбросить", "Reset")) { s.reset() }.controlSize(.small)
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
    private(set) var win: NSWindow?
    var isVisible: Bool { win?.isVisible ?? false }

    func show(engine: Engine) {
        if win == nil {
            let view = SettingsView(engine: engine)
            let host = NSHostingView(rootView: view)
            // меряем естественную высоту содержимого без прокрутки
            let ideal = NSHostingView(rootView: view.content).fittingSize
            let screen = NSScreen.main ?? NSScreen.screens[0]
            let vis = screen.visibleFrame                       // без строки меню и Dock
            let w = ideal.width
            let h = min(ideal.height, vis.height - 24)
            let win = NSWindow(contentRect: NSRect(x: vis.midX - w / 2, y: vis.minY + (vis.height - h) / 2, width: w, height: h),
                               styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            win.title = appName
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isMovableByWindowBackground = false            // иначе ползунки тянут всё окно
            win.isOpaque = false
            win.backgroundColor = .clear
            win.isReleasedWhenClosed = false
            win.contentView = host
            win.contentMinSize = NSSize(width: w, height: 320)
            // запас по высоте: подсказка про Фокус раскрывается
            win.contentMaxSize = NSSize(width: w, height: ideal.height + 220)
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
    let audio = AudioWatcher()
    let focus = FocusWatcher()
    let settingsWindow = SettingsWindow()
    var statusItem: NSStatusItem!
    var heat: Effect? = nil
    var announced = Set<Int>()                      // о каких порогах (15, 10) уже предупредили с последней зарядки
    var quietUntil = Date().addingTimeInterval(3)   // тишина после запуска и пробуждения
    var activity: NSObjectProtocol?
    var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        Log.write("— \(appName) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") запущен —")
        // не даём macOS усыплять приложение (App Nap), иначе события и анимации запаздывают
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                         reason: "vunGlow listens for system events")
        setupMenu()
        engine.backdrop.start()

        battery.onChange = { [weak self] changed in self?.batteryChanged(sourceChanged: changed) }
        battery.start()
        audio.onChange = { [weak self] change in
            guard let self, Date() > self.quietUntil else { return }
            switch change {
            case .connected: self.engine.play(Effects.airpodsOn)
            case .disconnected: self.engine.play(Effects.airpodsOff)
            case .away: self.engine.play(Effects.airpodsAway)
            }
        }
        audio.start()
        focus.onChange = { [weak self] on in
            self?.engine.play(on ? Effects.focusOn : Effects.focusOff)
        }
        focus.start()

        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.thermalChanged()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.engine.overlay.rebuild()
            self?.engine.backdrop.refresh()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.quietUntil = Date().addingTimeInterval(6)
            Log.write("Пробуждение")
            self.battery.poll()
        }
        // переключатели событий в настройках сразу влияют на постоянные эффекты
        Settings.shared.objectWillChange
            .debounce(for: .milliseconds(100), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refreshPersistent() }
            .store(in: &bag)
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.battery.poll() }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        thermalChanged()
    }

    // MARK: Ссылки vunglow:// (для «Команд»)

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { handle(url) }
        // ссылка «будит» приложение и забирает фокус у текущего окна — возвращаем его, если настройки закрыты
        if !settingsWindow.isVisible { NSApp.hide(nil) }
    }

    private func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "vunglow" else { return }
        let host = url.host?.lowercased() ?? ""
        let arg = url.pathComponents.dropFirst().first?.lowercased() ?? ""
        Log.write("Ссылка: \(url.absoluteString)")
        switch host {
        case "focus":
            guard arg == "on" || arg == "off" else { return }
            if !Settings.shared.focusLinked { Settings.shared.focusLinked = true }
            focus.set(arg == "on", source: "Команды")
        case "play":
            if let fx = Effects.byID(arg) { engine.play(fx, force: true) }
        case "settings":
            openSettings()
        case "debug":   // vunglow://debug/battery/10 — то же, что «Отладка → Проверить заряд»
            let parts = Array(url.pathComponents.dropFirst())
            if parts.count == 2, parts[0] == "battery", let p = Int(parts[1]), (1...100).contains(p) {
                Log.write("Отладка: проверка заряда \(p)%")
                announced = []
                battery.simulate(p)
            }
        default: break
        }
    }

    // MARK: События

    func batteryChanged(sourceChanged: Bool) {
        if sourceChanged {
            engine.play(battery.onAC ? Effects.charging(fromLow: battery.percent <= 15) : Effects.unplugged)
        }
        let p = battery.percent
        if battery.onAC {
            announced = []
        } else {
            // если заряд снова поднялся выше порога (например, ненадолго подключали зарядку) — можно предупредить ещё раз
            announced = announced.filter { p <= $0 + 2 }
            if p > 5 && p <= 10 && !announced.contains(10) {
                announced.formUnion([10, 15])
                Log.write("Предупреждение: 10% (заряд \(p)%)")
                engine.play(Effects.battery10)
            } else if p > 10 && p <= 15 && !announced.contains(15) {
                announced.insert(15)
                Log.write("Предупреждение: 15% (заряд \(p)%)")
                engine.play(Effects.battery15)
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
        if (was == nil) != (heat == nil) { Log.write("Нагрев: \(heat == nil ? "остыл" : "горячо")") }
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
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.dashed", accessibilityDescription: appName)
        let menu = NSMenu()
        let settings = NSMenuItem(title: L("Настройки…", "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let demo = NSMenuItem(title: L("Показать анимацию", "Show animation"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (i, fx) in Effects.demo.enumerated() {
            let item = NSMenuItem(title: fx.title, action: #selector(playDemo(_:)), keyEquivalent: "")
            item.target = self; item.tag = i
            sub.addItem(item)
        }
        demo.submenu = sub
        menu.addItem(demo)

        let debug = NSMenuItem(title: L("Отладка", "Debug"), action: nil, keyEquivalent: "")
        let dsub = NSMenu()
        for p in [15, 10, 5] {
            let item = NSMenuItem(title: L("Проверить заряд \(p)%", "Simulate battery \(p)%"), action: #selector(simulateBattery(_:)), keyEquivalent: "")
            item.target = self; item.tag = p
            dsub.addItem(item)
        }
        dsub.addItem(.separator())
        let log = NSMenuItem(title: L("Открыть журнал", "Open log"), action: #selector(openLog), keyEquivalent: "")
        log.target = self
        dsub.addItem(log)
        debug.submenu = dsub
        menu.addItem(debug)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("Выйти", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc func openSettings() { settingsWindow.show(engine: engine) }
    @objc func playDemo(_ sender: NSMenuItem) { engine.play(Effects.demo[sender.tag], force: true) }
    @objc func simulateBattery(_ sender: NSMenuItem) {
        Log.write("Отладка: проверка заряда \(sender.tag)%")
        announced = []
        battery.simulate(sender.tag)
    }
    @objc func openLog() {
        if !FileManager.default.fileExists(atPath: Log.url.path) { Log.write("Журнал создан") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSWorkspace.shared.open(Log.url) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
