// vunGlow — мягкое свечение по краям экрана Mac на системные события.
// by iamvun · MIT · Сборка: ./build.sh
//
// Свечение рисует шейдер Metal — каждый кадр, только пока идёт событие (в простое 0% процессора и видеокарты).
// Дизайн и хореография событий: notes/DESIGN.md.
//
// Работает без системных разрешений:
//  • батарея и зарядка — IOKit;
//  • AirPods и наушники — CoreAudio (смена устройства вывода звука);
//  • уведомления — момент показа баннера из системного журнала (log stream), цвет — по иконке приложения;
//  • Фокус — по записи системного файла режимов (FSEvents) и значку Фокуса в настройках Пункта управления
//    (запасные пути — ссылки vunglow://focus/on|off из «Команд» и файл режимов при Полном доступе к диску);
//  • авто-яркость — по обоям и светлой/тёмной теме, без записи экрана.

import AppKit
import SwiftUI
import Combine
import Metal
import QuartzCore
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
        #if GLOW_TEST
        return                                      // проверка кадров не должна вытеснять настоящий журнал
        #else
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
        #endif
    }
}

// MARK: - Математика хореографии (как в notes/design-preview.html)

@inline(__always) func clamp01(_ v: Double) -> Double { max(0, min(1, v)) }
func ss(_ x: Double) -> Double { let t = clamp01(x); return t * t * (3 - 2 * t) }
func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { ss((x - a) / (b - a)) }
/// Плавный переход от 0 к 1 между моментами a и b.
func seg(_ t: Double, _ a: Double, _ b: Double) -> Double { ss((t - a) / (b - a)) }
/// Мягкий «удар» с центром c и шириной w.
func bump(_ t: Double, _ c: Double, _ w: Double) -> Double { let k = (t - c) / w; return exp(-k * k) }
/// Пружинка «нажатия»: вдав за ~0.05 с, отскок около −0.2 в районе 0.33 с, к 0.8 с всё спокойно.
func sp(_ x: Double) -> Double { x < 0 ? 0 : (1 - exp(-x / 0.035)) * exp(-x / 0.2) * cos(x * 9.5) }
/// Кусочно-гладкая кривая по точкам [время, значение].
func env(_ p: [(Double, Double)], _ t: Double) -> Double {
    if t <= p[0].0 { return p[0].1 }
    for i in 1..<p.count where t <= p[i].0 {
        let (t0, v0) = p[i - 1], (t1, v1) = p[i]
        return v0 + (v1 - v0) * ss((t - t0) / (t1 - t0))
    }
    return p[p.count - 1].1
}

// MARK: - Цвета и темы

typealias RGB = (r: Double, g: Double, b: Double)
typealias Pal4 = [RGB]           // 4 оттенка, текут по контуру

func mixRGB(_ a: RGB, _ b: RGB, _ k: Double) -> RGB { (a.r + (b.r - a.r) * k, a.g + (b.g - a.g) * k, a.b + (b.b - a.b) * k) }
/// Блёклая версия (события-выключения): смешать с серым на 55%, затем v·0.85 + 30.
func greyed(_ c: RGB) -> RGB {
    let l = c.r * 0.3 + c.g * 0.59 + c.b * 0.11
    let m = mixRGB(c, (l, l, l), 0.55)
    return (m.r * 0.85 + 30, m.g * 0.85 + 30, m.b * 0.85 + 30)
}
/// Из одного выбранного цвета — 4 оттенка: сам цвет, +30% к белому, сдвиг RGB→BRG на 25%, RGB→GBR на 20%.
func fromOne(_ c: RGB) -> Pal4 {
    [c, mixRGB(c, (255, 255, 255), 0.3), mixRGB(c, (c.b, c.r, c.g), 0.25), mixRGB(c, (c.g, c.b, c.r), 0.2)]
}

enum Classic {
    static let red: Pal4    = [(255, 45, 45), (255, 90, 130), (255, 110, 60), (255, 60, 95)]
    static let green: Pal4  = [(40, 210, 95), (80, 235, 200), (60, 220, 140), (150, 240, 120)]
    static let blue: Pal4   = [(70, 150, 255), (150, 120, 255), (90, 190, 255), (120, 140, 255)]
    static let grey: Pal4   = [(130, 150, 185), (175, 185, 215), (145, 165, 200), (165, 175, 210)]
    static let silver: Pal4 = [(230, 235, 245), (165, 185, 220), (205, 215, 235), (185, 195, 225)]
    static let orange: Pal4 = [(255, 140, 0), (255, 85, 45), (255, 180, 50), (255, 115, 30)]
    static let indigo: Pal4 = [(85, 80, 235), (145, 90, 240), (100, 115, 245), (125, 80, 220)]
    static let dawn: Pal4   = [(255, 200, 130), (255, 150, 120), (255, 180, 150), (255, 135, 105)]
    static let away: Pal4   = [(140, 180, 225), (175, 200, 235), (125, 165, 215), (190, 210, 240)]
}

enum Theme: String, CaseIterable, Identifiable {
    case classic, radiance, aurora, sunset, neon, pastel
    var id: String { rawValue }
    var title: String {
        switch self {
        case .classic: return L("Классика", "Classic")
        case .radiance: return L("Сияние", "Radiance")
        case .aurora: return L("Аврора", "Aurora")
        case .sunset: return L("Закат", "Sunset")
        case .neon: return L("Неон", "Neon")
        case .pastel: return L("Пастель", "Pastel")
        }
    }
    /// 4 оттенка темы (для Классики — синий AirPods, им же рисуется кружок темы).
    var colors: Pal4 {
        switch self {
        case .classic: return Classic.blue
        case .radiance: return [(150, 95, 255), (255, 95, 190), (255, 160, 95), (80, 160, 255)]
        case .aurora: return [(40, 230, 150), (25, 195, 215), (110, 100, 255), (185, 110, 255)]
        case .sunset: return [(255, 115, 60), (255, 70, 120), (190, 70, 200), (255, 185, 80)]
        case .neon: return [(0, 230, 255), (255, 30, 200), (130, 50, 255), (30, 110, 255)]
        case .pastel: return [(255, 165, 200), (180, 165, 255), (140, 210, 255), (160, 235, 195)]
        }
    }
}

func hexToRGB(_ s: String) -> RGB? {
    let h = s.hasPrefix("#") ? String(s.dropFirst()) : s
    guard h.count == 6, let v = Int(h, radix: 16) else { return nil }
    return (Double((v >> 16) & 255), Double((v >> 8) & 255), Double(v & 255))
}
func rgbToHex(_ c: RGB) -> String {
    String(format: "#%02X%02X%02X", Int(max(0, min(255, c.r)).rounded()), Int(max(0, min(255, c.g)).rounded()), Int(max(0, min(255, c.b)).rounded()))
}

// MARK: - Настройки (сохраняются между запусками)

enum EventGroup: String, CaseIterable { case battery, charging, airpods, heat, focus, notify }

final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    static let defaults: [String: Any] = [
        "autoBrightness": true, "gain": 0.85, "satDark": 1.2, "thick": 1.0, "bloom": 0.8, "top": 0.55,
        "durationScale": 1.0, "theme": Theme.radiance.rawValue,
        "on.battery": true, "on.charging": true, "on.airpods": true, "on.heat": true, "on.focus": true, "on.notify": true,
        "focusLinked": false,
        "notifyDelay": 0.05,
    ]

    @Published var autoBrightness: Bool   { didSet { d.set(autoBrightness, forKey: "autoBrightness") } }
    @Published var gain: Double           { didSet { d.set(gain, forKey: "gain") } }            // яркость
    @Published var satDark: Double        { didSet { d.set(satDark, forKey: "satDark") } }      // насыщенность на тёмном
    @Published var thick: Double          { didSet { d.set(thick, forKey: "thick") } }          // толщина
    @Published var bloom: Double          { didSet { d.set(bloom, forKey: "bloom") } }          // ореол
    @Published var top: Double            { didSet { d.set(top, forKey: "top") } }              // яркость сверху
    @Published var durationScale: Double  { didSet { d.set(durationScale, forKey: "durationScale") } }
    @Published var theme: Theme           { didSet { d.set(theme.rawValue, forKey: "theme") } }
    @Published var custom: [String: String] { didSet { d.set(custom, forKey: "customColors") } }   // группа → #RRGGBB
    @Published var onBattery: Bool        { didSet { d.set(onBattery, forKey: "on.battery") } }
    @Published var onCharging: Bool       { didSet { d.set(onCharging, forKey: "on.charging") } }
    @Published var onAirPods: Bool        { didSet { d.set(onAirPods, forKey: "on.airpods") } }
    @Published var onHeat: Bool           { didSet { d.set(onHeat, forKey: "on.heat") } }
    @Published var onFocus: Bool          { didSet { d.set(onFocus, forKey: "on.focus") } }
    @Published var onNotify: Bool         { didSet { d.set(onNotify, forKey: "on.notify") } }
    /// Фокус уже приходил по ссылке из «Команд» — подсказку по настройке можно свернуть.
    @Published var focusLinked: Bool      { didSet { d.set(focusLinked, forKey: "focusLinked") } }

    private init() {
        let d = UserDefaults.standard      // локальная копия: self ещё не готов
        Settings.migrateFromEdgeGlow(d)
        d.register(defaults: Settings.defaults)
        autoBrightness = d.bool(forKey: "autoBrightness")
        gain = d.double(forKey: "gain")
        satDark = d.double(forKey: "satDark")
        thick = d.double(forKey: "thick")
        bloom = d.double(forKey: "bloom")
        top = d.double(forKey: "top")
        durationScale = d.double(forKey: "durationScale")
        theme = Theme(rawValue: d.string(forKey: "theme") ?? "") ?? .radiance
        custom = d.dictionary(forKey: "customColors") as? [String: String] ?? [:]
        onBattery = d.bool(forKey: "on.battery")
        onCharging = d.bool(forKey: "on.charging")
        onAirPods = d.bool(forKey: "on.airpods")
        onHeat = d.bool(forKey: "on.heat")
        onFocus = d.bool(forKey: "on.focus")
        onNotify = d.bool(forKey: "on.notify")
        focusLinked = d.bool(forKey: "focusLinked")
    }

    /// Самый первый запуск на этом Mac — поздороваться (AppDelegate.welcome).
    private(set) static var firstRun = false

    /// Один раз переносим из старой версии (EdgeGlow) включённые/выключенные события.
    /// Параметры свечения не переносим: теперь это другой движок с другими шкалами.
    private static func migrateFromEdgeGlow(_ d: UserDefaults) {
        guard !d.bool(forKey: "migrated.edgeglow") else { return }
        firstRun = true
        d.set(true, forKey: "migrated.edgeglow")
        for k in ["brightness", "thickness", "wave", "topDim", "smoothness", "speed", "pulse"] { d.removeObject(forKey: k) }
        guard let old = UserDefaults(suiteName: "app.edgeglow") else { return }
        for k in ["on.battery", "on.charging", "on.airpods", "on.heat", "on.focus"] {
            if let v = old.object(forKey: k) { d.set(v, forKey: k) }
        }
    }

    func isOn(_ g: EventGroup) -> Bool {
        switch g {
        case .battery: return onBattery
        case .charging: return onCharging
        case .airpods: return onAirPods
        case .heat: return onHeat
        case .focus: return onFocus
        case .notify: return onNotify
        }
    }

    func customColor(_ g: EventGroup) -> RGB? { custom[g.rawValue].flatMap(hexToRGB) }

    func resetLook() {
        let s = Settings.defaults
        autoBrightness = s["autoBrightness"] as! Bool
        gain = s["gain"] as! Double; satDark = s["satDark"] as! Double; thick = s["thick"] as! Double
        bloom = s["bloom"] as! Double; top = s["top"] as! Double; durationScale = s["durationScale"] as! Double
    }
}

// MARK: - Эффекты и их хореография (notes/DESIGN.md §4)

/// Параметры шейдера в один момент времени. Значения по умолчанию — как в превью.
struct Shape {
    var amp = 0.0, thick = 1.0, flow = 1.0, wob = 0.25, shim = 0.2
    var c1 = -1.0, c2 = -1.0            // точки события на контуре (доля периметра), −1 — нет
    var gather = 0.0, spread = 1.0      // свет собран у точек ↔ на всём контуре
    var cf = 2.0, crest = 0.0           // фронт смены цвета и его светящийся край
    var dent = 0.0, dw = 0.045          // «нажатие» и его ширина
    var pf = 4.0                        // сколько раз палитра проходит по контуру (уведомление — все цвета у угла)
}

/// Точки на контуре под пропорции экрана: 0 — середина низа, дальше через правый край, верх, левый край.
struct Points {
    let bot: Double, rm: Double, top: Double, lm: Double, port: Double, banner: Double
    init(aspect asp: Double) {
        let A = asp / 2, B = 0.5, L = 4 * (A + B)
        bot = 0; rm = (A + B) / L; top = 0.5; lm = (3 * A + 3 * B) / L
        port = (3 * A + 3 * B + 0.3) / L          // порт зарядки: левый край, на 0.3 высоты ниже середины
        banner = (A + 2 * B - 0.08) / L           // баннер уведомления: правый край, на 0.08 высоты ниже верха
    }
}

enum Kind { case alarm, on, off, away, calm }
enum FromColor { case battery, heat, focusOn }

struct Effect {
    var id: String
    var title: String
    var group: EventGroup
    var kind: Kind
    var classic: Pal4                    // цвет в теме «Классика»
    var duration: Double                 // секунды при длительности ×1
    var loop = false                     // состояние (5%, перегрев), а не разовое событие
    var from: FromColor? = nil           // из какого цвета перетекает
    var tint: Pal4? = nil                // цвета иконки приложения (уведомления)
    var app: String? = nil               // от какого приложения: цвета могут прийти посреди анимации
    var ink = false                      // на иконке есть чёрный — «вдавленная кнопка» в точке нажатия
    var shape: (Double, Points) -> Shape
}

enum Effects {
    static let airpodsOn = Effect(id: "apOn", title: L("AirPods подключены", "AirPods connected"), group: .airpods, kind: .on,
                                  classic: Classic.blue, duration: 2.9) { t, P in
        // Эталон: «тук-тук у ушей», затем свет расплывается на весь контур, цвета замирают, тихо гаснет.
        let b = bump(t, 0.1, 0.07) + 0.85 * bump(t, 0.44, 0.08)
        var s = Shape()
        s.c1 = P.lm; s.c2 = P.rm
        s.amp = min(1, env([(0, 0), (0.06, 0.55), (1.1, 0.7), (1.7, 0.55), (2.9, 0)], t) + 0.45 * b)
        s.thick = 1 + 0.35 * b
        s.flow = 1 - 0.85 * seg(t, 0.8, 1.6)
        s.gather = 1 - seg(t, 0.9, 1.8)
        s.spread = 0.03 + 0.25 * seg(t, 0.1, 1.5)
        s.dent = 0.9 * sp(t - 0.08) + 0.7 * sp(t - 0.42)
        return s
    }
    static let airpodsOff = Effect(id: "apOff", title: L("AirPods отключены", "AirPods disconnected"), group: .airpods, kind: .off,
                                   classic: Classic.grey, duration: 2.6) { t, P in
        var s = Shape()
        // свет сразу у ушей (без вспышки по кругу), стягивается в точку и тает
        s.c1 = P.lm; s.c2 = P.rm
        s.amp = env([(0, 0), (0.12, 0.7), (0.45, 0.65), (2.6, 0)], t)
        s.thick = 1 - 0.3 * seg(t, 0.3, 2.6)
        s.flow = 0.6
        s.gather = 1
        s.spread = 0.14 - 0.11 * seg(t, 0.15, 1.8)
        s.dent = 0.6 * sp(t - 0.04)
        return s
    }
    static let airpodsAway = Effect(id: "apAway", title: L("AirPods ушли на другое устройство", "AirPods moved to another device"),
                                    group: .airpods, kind: .away, classic: Classic.away, duration: 2.8) { t, P in
        var s = Shape()
        // два огонька от ушей стекают по бокам вниз, сходятся в середине низа («к телефону на столе»),
        // там мягкое нажатие — и гаснут. Никакой вспышки по всему контуру.
        let k = seg(t, 0.1, 1.45)
        s.c1 = P.rm * (1 - k)                    // правое ухо → середина низа
        s.c2 = P.lm + (1 - P.lm) * k             // левое ухо → середина низа (1 ≡ 0)
        s.amp = env([(0, 0), (0.18, 0.6), (1.5, 0.65), (1.75, 0.55), (2.8, 0)], t)
        s.thick = 1 - 0.25 * seg(t, 1.5, 2.8)
        s.flow = 0.5
        s.gather = 1
        s.spread = 0.07 - 0.03 * seg(t, 1.4, 2.4)
        s.dent = 0.5 * sp(t - 1.45)
        return s
    }
    static func charging(fromLow: Bool) -> Effect {
        Effect(id: "chg", title: L("Зарядка подключена", "Charging"), group: .charging, kind: .on, classic: Classic.green,
               duration: 2.8, from: fromLow ? .battery : nil) { t, P in
            var s = Shape()
            s.c1 = P.port
            s.amp = env([(0, 0), (0.2, 0.8), (0.4, 0.75), (1.4, 0.85), (2.8, 0)], t)
            s.thick = 0.85 + 0.2 * seg(t, 0.1, 1.4)
            s.flow = 1 - 0.85 * seg(t, 0.6, 1.5)
            s.gather = 1
            s.spread = 0.03 + 0.5 * seg(t, 0.05, 1.5)
            s.cf = seg(t, 0.08, 1.5) * 0.55
            s.crest = 0.45 * (1 - seg(t, 1.2, 2.2))
            s.dent = 1.1 * sp(t - 0.02)
            return s
        }
    }
    static let unplugged = Effect(id: "unplug", title: L("Зарядка отключена", "Unplugged"), group: .charging, kind: .off,
                                  classic: Classic.silver, duration: 2.6) { t, P in
        var s = Shape()
        // свет сразу у порта (без вспышки по кругу) и втягивается в него, как вытянутый кабель
        s.c1 = P.port
        s.amp = env([(0, 0), (0.1, 0.75), (0.4, 0.7), (2.6, 0)], t)
        s.thick = 1 - 0.3 * seg(t, 0.3, 2.6)
        s.flow = 0.6
        s.gather = 1
        s.spread = 0.2 - 0.17 * seg(t, 0.1, 2)
        s.dent = 0.6 * sp(t - 0.02)
        return s
    }
    static let battery15 = Effect(id: "b15", title: L("Батарея 15%", "Battery 15%"), group: .battery, kind: .alarm,
                                  classic: Classic.red, duration: 2.8) { t, _ in
        var s = Shape()
        s.amp = env([(0, 0), (0.22, 0.8), (0.6, 0.65), (1.1, 0.95), (2.8, 0)], t)
        s.thick = 1 + 0.2 * bump(t, 1.1, 0.3)
        s.flow = 0.2
        s.dent = 0.55 * sp(t - 0.02) + 0.35 * sp(t - 1)
        return s
    }
    static let battery10 = Effect(id: "b10", title: L("Батарея 10%", "Battery 10%"), group: .battery, kind: .alarm,
                                  classic: Classic.red, duration: 3.2) { t, _ in
        var s = Shape()
        s.amp = env([(0, 0), (0.22, 0.8), (0.55, 0.6), (0.95, 0.9), (1.4, 0.6), (1.8, 0.9), (3.2, 0)], t)
        s.flow = 0.2
        s.dent = 0.55 * sp(t - 0.02) + 0.4 * sp(t - 0.88) + 0.4 * sp(t - 1.73)
        return s
    }
    static let battery5 = Effect(id: "b5", title: L("Батарея 5%", "Battery 5%"), group: .battery, kind: .alarm,
                                 classic: Classic.red, duration: 1.9, loop: true) { t, _ in
        let b = bump(t, 0.24, 0.12) + 0.7 * bump(t, 0.56, 0.12)     // удары мягче: без вспышки всем контуром
        var s = Shape()
        s.amp = 0.2 + 0.55 * b
        s.flow = 0.15
        s.dent = 0.5 * sp(t - 0.16) + 0.35 * sp(t - 0.44)
        return s
    }
    static let hot = Effect(id: "hot", title: L("Нагрев", "Overheating"), group: .heat, kind: .alarm,
                            classic: Classic.orange, duration: 6, loop: true) { t, _ in
        let w = t / 6 * 2 * Double.pi
        var s = Shape()
        s.amp = 0.45 + 0.1 * sin(w)
        s.thick = 1 + 0.1 * sin(w + 1)
        s.flow = 0.15; s.wob = 0.4; s.shim = 0.2
        return s
    }
    static let cool = Effect(id: "cool", title: L("Остыл", "Cooled down"), group: .heat, kind: .on, classic: Classic.blue,
                             duration: 2.6, from: .heat) { t, P in
        var s = Shape()
        // нажатие в середине верха, оттуда свет стекает по бокам вниз (а не загорается весь контур разом)
        s.c1 = P.top
        s.gather = 1
        s.spread = 0.04 + 0.5 * seg(t, 0.05, 1.5)
        s.amp = env([(0, 0), (0.06, 0.85), (1.4, 0.7), (2.6, 0)], t)
        s.thick = 1.05 - 0.25 * seg(t, 0.2, 1.8)
        s.flow = 0.8 - 0.65 * seg(t, 0.4, 1.4)
        s.wob = 0.5 - 0.4 * seg(t, 0.2, 1.6)
        s.cf = seg(t, 0.1, 1.4) * 0.55
        s.dent = 0.6 * sp(t - 0.03)
        return s
    }
    static let focusOn = Effect(id: "focusOn", title: L("Фокусирование включено", "Focus on"), group: .focus, kind: .calm,
                                classic: Classic.indigo, duration: 3.6) { t, P in
        var s = Shape()
        s.c1 = P.top
        s.amp = env([(0, 0), (0.1, 0.45), (1.5, 0.7), (2.2, 0.55), (3.6, 0)], t)
        s.thick = 0.8 + 0.3 * seg(t, 0.2, 2)
        s.flow = 0.6 - 0.5 * seg(t, 0.3, 1.6)
        s.gather = 1
        s.spread = 0.04 + 0.5 * seg(t, 0.1, 1.8)
        s.dent = 0.5 * sp(t - 0.05)
        return s
    }
    static let focusOff = Effect(id: "focusOff", title: L("Фокусирование выключено", "Focus off"), group: .focus, kind: .off,
                                 classic: Classic.dawn, duration: 2.8, from: .focusOn) { t, P in
        var s = Shape()
        s.c1 = P.bot
        s.gather = 1
        s.spread = 0.04 + 0.5 * seg(t, 0.05, 1.5)
        s.amp = env([(0, 0), (0.08, 0.65), (1.4, 0.65), (2.8, 0)], t)
        s.flow = 0.6 - 0.5 * seg(t, 0.4, 1.4)
        s.cf = seg(t, 0.1, 1.5) * 0.55
        s.dent = 0.5 * sp(t - 0.03)
        return s
    }

    /// Уведомление: лёгкий отклик, когда баннер начинает выезжать, твёрдое «тук», когда он встаёт на место (~0.3 с).
    static func notification(tint: Pal4? = nil, app: String? = nil) -> Effect {
        Effect(id: "notif", title: L("Уведомление", "Notification"), group: .notify, kind: .on, classic: Classic.blue,
               duration: 2.2, tint: tint, app: app) { t, P in
            var s = Shape()
            s.c1 = P.banner
            s.gather = 1
            s.amp = env([(0, 0), (0.05, 0.7), (0.32, 1.3), (0.8, 0.9), (2.2, 0)], t)
            s.thick = 0.95 + 0.3 * bump(t, 0.32, 0.12)
            s.flow = 0.6 - 0.5 * seg(t, 0.3, 1.2)
            s.spread = 0.025 + 0.16 * seg(t, 0.05, 1)
            s.dent = 0.35 * sp(t - 0.02) + sp(t - 0.3)
            s.dw = 0.04
            s.pf = 13
            return s
        }
    }
    /// Повтор от того же приложения в пределах 10 с — только маленькое «тук».
    static func notificationRepeat(tint: Pal4? = nil, app: String? = nil) -> Effect {
        Effect(id: "notifRep", title: L("Уведомление (повтор)", "Notification (repeat)"), group: .notify, kind: .on,
               classic: Classic.blue, duration: 1.1, tint: tint, app: app) { t, P in
            var s = Shape()
            s.c1 = P.banner
            s.gather = 1
            s.amp = env([(0, 0), (0.05, 0.6), (0.28, 1), (1.1, 0)], t)
            s.flow = 0.15
            s.spread = 0.05
            s.dent = 0.8 * sp(t - 0.26)
            s.dw = 0.04
            s.pf = 13
            return s
        }
    }

    static let demo: [Effect] = [battery15, battery10, battery5, charging(fromLow: true), unplugged,
                                 airpodsOn, airpodsOff, airpodsAway, hot, cool, focusOn, focusOff,
                                 notification(), notificationRepeat()]

    static func byID(_ id: String) -> Effect? { demo.first { $0.id.lowercased() == id.lowercased() } }

    /// Что проигрывать по кнопке ▶ в строке события.
    static func preview(_ g: EventGroup) -> Effect {
        switch g {
        case .battery: return battery15
        case .charging: return charging(fromLow: true)
        case .airpods: return airpodsOn
        case .heat: return cool
        case .focus: return focusOn
        case .notify: return notification(tint: AppTint.of("com.apple.mail"))
        }
    }

    /// Главное событие группы — его цвет показывается в строке настроек.
    static func main(_ g: EventGroup) -> Effect {
        switch g {
        case .battery: return battery15
        case .charging: return charging(fromLow: false)
        case .airpods: return airpodsOn
        case .heat: return hot
        case .focus: return focusOn
        case .notify: return notification()
        }
    }
}

/// Цвета события с учётом темы, «тревоги тёплые» и своего цвета (DESIGN.md §3, §7).
enum Colors {
    static func of(_ e: Effect) -> Pal4 {
        let s = Settings.shared
        if let c = s.customColor(e.group) {
            let p = fromOne(c)
            switch e.kind {
            case .off: return p.map(greyed)
            case .away: return p.map { mixRGB(greyed($0), (150, 185, 225), 0.65) }
            default: return e.id == "cool" ? themed(e) : p      // «остыл» — не цвет нагрева
            }
        }
        if let p = e.tint { return p }                           // уведомление — цветами иконки приложения
        return themed(e)
    }

    private static func themed(_ e: Effect) -> Pal4 {
        let theme = Settings.shared.theme
        if e.kind == .alarm || theme == .classic { return e.classic }
        let t = theme.colors
        switch e.kind {
        case .off: return t.map(greyed)
        case .away: return t.map { mixRGB(greyed($0), (150, 185, 225), 0.65) }
        case .calm: return [t[2], t[3], t[0], t[3]]
        default: return t
        }
    }

    static func from(_ e: Effect) -> Pal4 {
        switch e.from {
        case .battery: return of(Effects.battery15)
        case .heat: return of(Effects.hot)
        case .focusOn: return of(Effects.focusOn)
        case nil: return of(e)
        }
    }

    /// Подпись под событием в настройках.
    static func caption(_ g: EventGroup) -> String {
        let s = Settings.shared
        if s.customColor(g) != nil { return L("свой цвет", "custom color") }
        if g == .battery || g == .heat { return L("тревога · всегда тёплый", "alert · always warm") }
        if g == .notify { return L("цвет иконки приложения", "app icon color") }
        if s.theme == .classic { return L("классический", "classic") }
        return L("из темы «\(s.theme.title)»", "from “\(s.theme.title)”")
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
            if let url, Backdrop.readable(url) {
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

    /// Можно ли открыть картинку без вопроса macOS «Разрешить доступ к папке…». «Загрузки», «Рабочий стол», «Документы»,
    /// iCloud, внешние диски и папки других приложений защищены — туда не лезем, хватает светлой/тёмной темы.
    static func readable(_ url: URL, home: String = NSHomeDirectory()) -> Bool {
        let p = url.resolvingSymlinksInPath().path
        if p.contains(".photoslibrary/") { return false }
        return ["/System/", "/Library/", "/Users/Shared/", home + "/Pictures/",
                home + "/Library/Application Support/com.apple.wallpaper/"].contains { p.hasPrefix($0) }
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

// MARK: - Шейдер (перенос из notes/design-preview.html, с поправками под настоящий экран)
//
// Поправки относительно превью:
//  • скругление углов — как у экрана Mac (≈12 pt), иначе в углах были бы яркие «пятна»;
//  • координата вдоль контура плавно сшита на диагоналях углов — без шва на толстом свечении;
//  • вырез камеры обтекается;
//  • время перелива — накопленная фаза (CPU), а не «время × скорость»: замедление перелива
//    в конце события — плавная остановка, без рывка цветов по кругу;
//  • шум и дизеринг — на целочисленном хеше (sin-хеш на GPU даёт узоры);
//  • пиксели дальше dmax от края не считаются вовсе.

struct GlowUniforms {
    var Rx: Float = 1, Ry: Float = 1, ph: Float = 0, seed: Float = 0
    var amp: Float = 0, thick: Float = 1, wob: Float = 0.25, shim: Float = 0.2
    var sat: Float = 1.2, bloom: Float = 0.8, c1: Float = -1, c2: Float = -1
    var gather: Float = 0, spread: Float = 1, cf: Float = 2, crest: Float = 0
    var dent: Float = 0, dw: Float = 0.045, corner: Float = 0.0125, top: Float = 0.55
    var dmax: Float = 0.2, nx0: Float = 0, nx1: Float = 0, ny: Float = 9, pf: Float = 4, ink: Float = 0
    var a: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var b: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
}

let glowShader = """
#include <metal_stdlib>
using namespace metal;

struct U {
    float Rx, Ry, ph, seed, amp, thick, wob, shim, sat, bloom, c1, c2, gather, spread, cf, crest,
          dent, dw, corner, top, dmax, nx0, nx1, ny, pf, ink;
    float4 a[4];
    float4 b[4];
};
struct VO { float4 pos [[position]]; };

vertex VO glowVertex(uint vid [[vertex_id]]) {
    const float2 p[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    VO o; o.pos = float4(p[vid], 0, 1); return o;
}

static float hashu(uint2 q) {
    q = q * uint2(1597334673u, 3812015801u);
    uint n = (q.x ^ q.y) * 1597334673u;
    n ^= n >> 16; n *= 2246822519u; n ^= n >> 13;
    return float(n) * (1.0 / 4294967295.0);
}
static float vn(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    uint2 k = uint2(int2(i) + 4096);
    float a = hashu(k), b = hashu(k + uint2(1, 0)), c = hashu(k + uint2(0, 1)), d = hashu(k + uint2(1, 1));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}
static float fbm(float2 p) {
    float s = 0.0, a = 0.5;
    for (int i = 0; i < 3; i++) { s += a * vn(p); p = p * 2.03 + 17.0; a *= 0.5; }
    return s / 0.875;
}
static float fm(float x, float y) { return x - y * floor(x / y); }
static float wt(float x, float c) {
    float d = abs(x - c); d = min(d, 4.0 - d);
    float w = max(0.0, 1.0 - d); return w * w * (3.0 - 2.0 * w);
}
static float3 pal(constant float4 *k, float x) {
    x = fm(x, 4.0);
    float w0 = wt(x, 0.0), w1 = wt(x, 1.0), w2 = wt(x, 2.0), w3 = wt(x, 3.0);
    float3 c = sqrt(k[0].rgb) * w0 + sqrt(k[1].rgb) * w1 + sqrt(k[2].rgb) * w2 + sqrt(k[3].rgb) * w3;
    c /= max(w0 + w1 + w2 + w3, 1e-3);
    return c * c;
}
static float cyc(float a, float b) { float d = abs(a - b); return min(d, 1.0 - d); }

fragment half4 glowFragment(VO in [[stage_in]], constant U &u [[buffer(0)]]) {
    float2 R = float2(u.Rx, u.Ry);
    float2 fc = float2(in.pos.x, R.y - in.pos.y);          // ось y вверх, как в превью
    float2 uv = fc / R;
    float asp = R.x / R.y;
    float2 p = (uv - 0.5) * float2(asp, 1.0);
    float A = asp * 0.5, B = 0.5, L = 4.0 * (A + B);

    // расстояние от края: скруглённый прямоугольник экрана + вырез камеры
    float r = u.corner;
    float2 q = abs(p) - float2(A - r, B - r);
    float d = max(-(length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r), 0.0);
    if (u.ny < B) {
        float ex = max(max(u.nx0 - p.x, 0.0), p.x - u.nx1);
        float ey = max(u.ny - p.y, 0.0);
        d = min(d, length(float2(ex, ey)));
    }
    if (d > u.dmax) return half4(0.0);
    if (u.ny < B && p.y > u.ny && p.x > u.nx0 && p.x < u.nx1) return half4(0.0);   // под вырезом пикселей нет

    // координата вдоль контура (0 — середина низа → правый край → верх → левый край), сшитая на диагоналях углов
    float ux = p.x > 0.0 ? A + (p.y + B) : 3.0 * A + 2.0 * B + (B - p.y);
    float uy = p.y < 0.0 ? (p.x >= 0.0 ? p.x : L + p.x) : A + 2.0 * B + (A - p.x);
    float side = (A - abs(p.x)) - (B - abs(p.y));
    float s = mix(ux, uy, smoothstep(-0.025, 0.025, side)) / L;

    float2 cp = float2(cos(6.2831853 * s), sin(6.2831853 * s));
    float n1 = fbm(cp * 1.3 + float2(u.ph * 0.07, -u.ph * 0.05));
    float n2 = fbm(cp * 2.4 - float2(u.ph * 0.12, u.ph * 0.10) + 5.0);
    float dd = 1.0;
    if (u.c1 >= 0.0) dd = cyc(s, u.c1);
    if (u.c2 >= 0.0) dd = min(dd, cyc(s, u.c2));
    float G = u.c1 < 0.0 ? 1.0 : exp(-pow(dd / u.dw, 2.0));
    float W = 0.012 * u.thick * (1.0 + u.dent * G) * (1.0 + u.wob * (n1 - 0.5) * 1.4);
    W = max(W, 1e-4);
    float core = exp(-pow(d / W, 1.8));
    float glow = 0.3 * exp(-d / (W * 2.2 * u.bloom));
    float I = (core + glow) * (1.0 + u.shim * (n2 - 0.5)) * (1.0 + 0.35 * max(u.dent, 0.0) * G);
    I *= mix(1.0, u.top, smoothstep(0.05, 0.45, p.y));
    float lit = mix(1.0, max(exp(-pow(dd / max(u.spread, 0.004), 2.0)), 0.04), u.gather);
    lit += u.crest * exp(-pow((dd - u.cf) / 0.02, 2.0));
    I *= lit * u.amp;
    I *= 1.0 - smoothstep(u.dmax * 0.6, u.dmax, d);            // к границе расчёта свет сходит в ноль плавно, без кромки

    float x = s * u.pf + (n1 - 0.5) * 1.6 + u.ph * 0.045;
    float3 ca = pal(u.a, x), cb = pal(u.b, x);
    float k = 1.0 - smoothstep(u.cf - 0.05, u.cf + 0.05, dd);
    float3 col = mix(ca, cb, k);
    float l = dot(col, float3(0.299, 0.587, 0.114));
    col = clamp(l + (col - l) * u.sat, 0.0, 1.0);
    col *= mix(1.0, 0.9, core);                              // ядро не белеет
    // треугольный дизеринг ±1.5/255 (как у прежних масок) — без ступенек в мягком хвосте ореола на тёмном
    uint2 sd = uint2(in.pos.xy) + uint2(uint(u.seed) * 7919u, uint(u.seed) * 104729u);
    float tri = hashu(sd) + hashu(sd + uint2(1913u, 7333u)) - 1.0;
    float a0 = clamp(I, 0.0, 1.0);
    float al = a0 > 0.0008 ? clamp(a0 + tri * 1.5 / 255.0, 0.0, 1.0) : 0.0;
    // «чернила» (чёрный на иконке: Bybit, TikTok…) — вдавленная кнопка, как громкость на iPhone: глубокая тень
    // у самого края в точке нажатия, цвета приложения светятся вокруг неё. Чёрный не смешивается с переливом.
    if (u.ink > 0.0 && u.c1 >= 0.0) {
        float Gi = exp(-pow(dd / (u.dw * 0.75), 2.0));
        float edge = exp(-pow(d / (W * 1.25), 2.0));
        float ab = clamp(u.ink * Gi * edge, 0.0, 0.96);
        return half4(half3(col * al * (1.0 - ab)), half(ab + al * (1.0 - ab)));
    }
    return half4(half3(col * al), half(al));
}
"""

/// Рисует один кадр свечения в текстуру (экранную или для проверки).
final class GlowRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    // 8 бит + дизеринг в шейдере: ступенек нет, а кадры вдвое легче, чем в 16-битном формате
    static let pixelFormat = MTLPixelFormat.bgra8Unorm

    init?() {
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue() else { return nil }
        do {
            let lib = try dev.makeLibrary(source: glowShader, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "glowVertex")
            d.fragmentFunction = lib.makeFunction(name: "glowFragment")
            d.colorAttachments[0].pixelFormat = GlowRenderer.pixelFormat
            pipeline = try dev.makeRenderPipelineState(descriptor: d)
        } catch {
            Log.write("Шейдер не собрался: \(error)")
            return nil
        }
        device = dev; queue = q
    }

    func encode(_ u: GlowUniforms?, into texture: MTLTexture, on cb: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        if var u {
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<GlowUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.endEncoding()
    }
}

/// Геометрия экрана для шейдера.
struct ScreenGeometry {
    var size: CGSize                // в точках
    var scale: CGFloat
    var notch: CGRect?              // в точках, от левого верхнего угла

    static func main() -> ScreenGeometry? {
        guard let screen = NSScreen.screens.first else { return nil }
        let f = screen.frame
        var notch: CGRect? = nil
        if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea, r.minX > l.maxX {
            notch = CGRect(x: l.maxX - f.minX, y: 0, width: r.minX - l.maxX, height: screen.safeAreaInsets.top)
        }
        return ScreenGeometry(size: f.size, scale: screen.backingScaleFactor, notch: notch)
    }

    var aspect: Double { Double(size.width / max(1, size.height)) }

    func apply(to u: inout GlowUniforms) {
        u.Rx = Float(size.width * scale); u.Ry = Float(size.height * scale)
        let H = Double(max(1, size.height))
        u.corner = Float(12.0 / H)                              // скругление экрана Mac ≈ 12 pt
        if let n = notch, n.width > 0, n.height > 0 {
            let W = Double(size.width), asp = aspect
            u.nx0 = Float((Double(n.minX) / W - 0.5) * asp)
            u.nx1 = Float((Double(n.maxX) / W - 0.5) * asp)
            u.ny = Float(0.5 - Double(n.height) / H)
        } else { u.ny = 9 }
    }
}

// MARK: - Проигрыватель: какое событие сейчас на экране и его параметры на этот кадр

final class Engine {
    let backdrop = Backdrop()
    private(set) var overlay: Overlay!

    private struct Run { var fx: Effect; var start: Double; var tintAt: Double? = nil; var tintFrom: Pal4? = nil }
    private var oneOff: Run?                    // разовое событие (или показ из меню)
    private var next: Effect?                   // пришло новое, пока играло старое: старое гаснет за 0.18 с, потом новое
    private var handoff: Double?
    private var persistent: Run?                // состояние: батарея 5%, перегрев
    private var persistentFadeStart: Double?
    private var looping = false                 // крутим эталон по кругу, пока тянут ползунок
    private var phase = Double.random(in: 0..<100)   // накопленный перелив цвета
    private var light: Double?                        // сглаженная «светлость» фона: меняется плавно, без скачков
    private var lastTick: Double?
    private var frame: UInt32 = 0

    static let response = 0.15                  // отклик не растягивается ползунком «Длительность»
    /// Мягкое появление любого события: яркость нарастает за 0.35 с по плавной кривой (без вспышки),
    /// общая длительность не меняется — сдвигается только самый пик.
    static let attackTime = 0.35
    static func attack(_ t: Double) -> Double {
        let x = min(1, max(0, t / attackTime))
        return x * x * x * (x * (6 * x - 15) + 10)
    }

    init(headless: Bool = false) { if !headless { overlay = Overlay(engine: self) } }

    /// Для проверки кадров (tools/render_test.swift): параметры события в момент t.
    func uniformsAt(_ fx: Effect, t: Double, geo: ScreenGeometry) -> GlowUniforms? {
        let now = 1000.0
        oneOff = Run(fx: fx, start: now - t); lastTick = nil
        return uniforms(now: now, geo: geo)
    }

    var persistentID: String? { persistent?.fx.id }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // Время события с учётом ползунка «Длительность» (отклик всегда мгновенный).
    private var k: Double { max(0.5, Settings.shared.durationScale) }
    private func local(_ t: Double) -> Double { t < Engine.response ? t : Engine.response + (t - Engine.response) / k }
    private func length(_ fx: Effect) -> Double { Engine.response + (fx.duration - Engine.response) * k }
    /// Сколько длится показ состояния из меню/по ссылке.
    private func demoLength(_ fx: Effect) -> Double { min(max(3 * length(fx), 5), 8) }

    /// Разовое событие. force — показать даже если группа выключена (превью, меню).
    func play(_ fx: Effect, force: Bool = false) {
        guard force || Settings.shared.isOn(fx.group) else { return }
        backdrop.refresh()
        let now = CACurrentMediaTime()
        if oneOff != nil && overlay != nil {           // мягкая передача вместо обрыва (в проверке кадров — сразу)
            next = fx
            if handoff == nil { handoff = now }
        } else {
            oneOff = Run(fx: fx, start: now)
        }
        overlay?.wake()
    }

    func setPersistent(_ fx: Effect?) {
        if fx?.id == persistent?.fx.id {
            // состояние начало гаснуть, но снова нужно (выключили и сразу включили) — иначе оно бы тихо пропало
            if let fx, persistentFadeStart != nil { persistent = Run(fx: fx, start: CACurrentMediaTime()); persistentFadeStart = nil; overlay?.wake() }
            return
        }
        if let fx {
            persistent = Run(fx: fx, start: CACurrentMediaTime())
            persistentFadeStart = nil
            overlay?.wake()
        } else if persistent != nil {
            if oneOff == nil { persistentFadeStart = CACurrentMediaTime(); overlay?.wake() }   // тихо гаснет за 1 с
            else { persistent = nil }
        }
    }

    // MARK: Предпросмотр в настройках: пока тянешь ползунок — эталон крутится по кругу с новыми значениями
    func beginLoop() {
        looping = true
        if oneOff == nil { play(Effects.airpodsOn, force: true) }
    }
    func endLoop() { looping = false }

    /// Параметры на текущий кадр; nil — показывать нечего (окно очищается, отрисовка останавливается).
    func uniforms(now: Double, geo: ScreenGeometry) -> GlowUniforms? {
        let dt = lastTick.map { min(0.1, max(0, now - $0)) } ?? 0
        lastTick = now

        // разовое событие
        if var run = oneOff {
            let t = now - run.start
            let total = run.fx.loop ? demoLength(run.fx) : length(run.fx)
            if t > total {
                if looping && !run.fx.loop {
                    run.start = now; oneOff = run
                } else {
                    oneOff = nil
                    if persistent != nil { persistent?.start = now; persistentFadeStart = nil }   // состояние возвращается мягко
                }
            }
        }

        // новое событие ждёт, пока старое мягко погаснет
        var handFade = 1.0
        if let h = handoff {
            let ht = now - h
            if ht >= 0.18 || oneOff == nil {
                if let fx = next { oneOff = Run(fx: fx, start: now) }
                next = nil; handoff = nil
            } else {
                handFade = 1 - seg(ht, 0, 0.18)
            }
        }

        var fade = 1.0
        let run: Run
        let tl: Double
        if let r = oneOff {
            run = r
            let t = now - r.start
            if r.fx.loop {
                let D = length(r.fx)
                tl = local(t.truncatingRemainder(dividingBy: D))
                let total = demoLength(r.fx)
                fade = Engine.attack(t) * (1 - seg(t, total - 1, total))
            } else {
                tl = local(t)
                fade = Engine.attack(t)
            }
        } else if let r = persistent {
            run = r
            let t = now - r.start
            tl = local(t.truncatingRemainder(dividingBy: length(r.fx)))
            fade = Engine.attack(t)
            if let f = persistentFadeStart {
                let ft = now - f
                if ft > 1 { persistent = nil; persistentFadeStart = nil; return nil }
                fade *= 1 - seg(ft, 0, 1)
            }
        } else {
            lastTick = nil
            light = nil                                               // следующее событие начнётся сразу с нужной яркости
            if phase > 2000 { phase = Double.random(in: 0..<100) }   // сбрасываем, только когда на экране ничего нет — без скачка
            return nil
        }

        let s = Settings.shared
        var sh = run.fx.shape(tl, Points(aspect: geo.aspect))
        let rawAmp = sh.amp * fade * handFade
        if reduceMotion {
            sh.flow = 0; sh.dent = 0; sh.gather = 0; sh.crest = 0
            if sh.cf < 2 { sh.cf = sh.cf / 0.55 * 1.2 }          // смена цвета — общим перетеканием, без фронта
        }
        phase += sh.flow * dt
        // авто-яркость перетекает за ~0.4 с — при смене рабочего стола, темы или обоев прямо посреди анимации
        let target = s.autoBrightness ? backdrop.light : 0
        let lt = light.map { $0 + (target - $0) * (1 - exp(-dt / 0.4)) } ?? target
        light = lt

        // на светлом фоне свет ярче и плотнее по цвету, иначе он теряется на белом
        var amp = min(run.fx.group == .notify ? 1.4 : 1.25, rawAmp * s.gain * (1 + 0.6 * lt))   // верх приглушён — уведомлению запас
        if run.fx.group == .battery { amp = max(amp, rawAmp * 0.75) }      // предупреждение должно быть видно
        let thick = sh.thick * s.thick
        let bloom = max(0.3, s.bloom)

        var u = GlowUniforms()
        geo.apply(to: &u)
        frame &+= 1
        u.ph = Float(phase); u.seed = Float(frame % 4096)
        u.amp = Float(amp); u.thick = Float(thick); u.wob = Float(sh.wob); u.shim = Float(sh.shim)
        u.sat = Float(s.satDark + (1.15 - s.satDark) * lt)
        u.bloom = Float(bloom)
        u.c1 = Float(sh.c1); u.c2 = Float(sh.c2)
        u.gather = Float(sh.gather); u.spread = Float(sh.spread)
        u.cf = Float(sh.cf); u.crest = Float(sh.crest)
        u.dent = Float(sh.dent); u.dw = Float(sh.dw); u.pf = Float(sh.pf)
        if run.fx.ink {                                              // тень живёт вместе со светом, глубже всего — в миг нажатия
            u.ink = Float(min(1, sh.amp * fade * handFade) * (0.75 + 0.25 * min(1, max(0, sh.dent))))
        }
        u.top = Float(s.top)
        // дальше этого расстояния от края свет < 1/1000 — такие пиксели шейдер пропускает
        let W = 0.012 * thick * (1 + max(sh.dent, 0)) * (1 + sh.wob * 0.7)
        u.dmax = Float(max(4 * W, 14 * W * bloom) + 0.004)

        var to = Colors.of(run.fx)
        // цвета иконки приложения пришли посреди анимации (App Store ответил) — плавно перетекаем в них за 0.5 с
        if run.fx.tint == nil, let id = run.fx.app, let p = AppTint.cached(id), oneOff?.start == run.start {
            oneOff?.fx.tint = p; oneOff?.fx.ink = AppTint.ink(id); oneOff?.tintAt = now; oneOff?.tintFrom = to
            Log.write("Цвет \(id): подхвачен на лету")
        }
        if let r = oneOff, r.start == run.start, let at = r.tintAt, let was = r.tintFrom {
            let k = seg(now - at, 0, 0.5)
            to = (0..<4).map { mixRGB(was[$0], Colors.of(r.fx)[$0], k) }
        }
        let from = run.fx.from == nil ? to : Colors.from(run.fx)
        let depth = 1 - 0.22 * lt                                     // «глубина» цвета на светлом
        func v(_ c: RGB) -> SIMD4<Float> { SIMD4(Float(c.r / 255 * depth), Float(c.g / 255 * depth), Float(c.b / 255 * depth), 1) }
        u.a = (v(from[0]), v(from[1]), v(from[2]), v(from[3]))
        u.b = (v(to[0]), v(to[1]), v(to[2]), v(to[3]))
        // диагностика: один раз за событие, около пика — что реально уходит в шейдер
        let tNow = now - run.start
        if tNow > 0.4, diagLogged != run.start {
            diagLogged = run.start
            Log.write(String(format: "Свечение «%@»: яркость %.2f (сырая %.2f), фон %.2f, толщина %.2f",
                             run.fx.id, amp, rawAmp, lt, thick))
            if !amp.isFinite || !lt.isFinite { light = nil; Log.write("Свечение: сбой чисел — сбрасываю яркость фона") }
        }
        return u
    }
    private var diagLogged = -1.0

    /// Только состояние (без разового события) — можно рисовать реже, 30 кадров/с.
    var onlyPersistent: Bool { oneOff == nil && persistent != nil }
}

// MARK: - Окно поверх всего и отрисовка по кадрам

final class GlowView: NSView {
    override func makeBackingLayer() -> CALayer { CAMetalLayer() }
    override var isFlipped: Bool { true }
}

final class Overlay: NSObject {
    private weak var engine: Engine?
    private var win: NSWindow?
    private var metal: CAMetalLayer?
    /// Отладка (vunglow://debug/capture): на минуту свечение можно снять скриншотом — проверить, что реально на экране.
    static var capturableUntil = Date.distantPast
    private let renderer = GlowRenderer()
    private var geo = ScreenGeometry.main() ?? ScreenGeometry(size: CGSize(width: 1440, height: 900), scale: 2, notch: nil)
    private var link: AnyObject?                // CADisplayLink (macOS 14+) или Timer
    private var drewEmpty = true

    init(engine: Engine) {
        self.engine = engine
        super.init()
        if renderer == nil { Log.write("Metal недоступен — свечение не будет показано") }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.win?.orderFrontRegardless()
        }
    }

    /// Окно свечения создаётся заново на каждое событие и уничтожается после — ровно как при свежем запуске.
    /// Долгоживущее окно (часы работы, сон Mac, смена столов) трижды переставало показываться,
    /// хотя кадры рисовались; свежее окно показывается всегда. В простое окна нет вовсе — «снимок окна» не цепляет.
    private func makeWindow() {
        guard let screen = NSScreen.screens.first else { return }
        if let g = ScreenGeometry.main() { geo = g }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.sharingType = Overlay.capturableUntil > Date() ? .readOnly : .none   // не попадает в скриншоты (кроме отладки)
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.canHide = false
        w.setAccessibilityElement(false)              // VoiceOver не должен натыкаться на пустое окно во весь экран
        let v = GlowView(frame: NSRect(origin: .zero, size: screen.frame.size))
        v.setAccessibilityElement(false)
        v.wantsLayer = true
        v.autoresizingMask = [.width, .height]
        w.contentView = v
        guard let m = v.layer as? CAMetalLayer else { return }
        m.device = renderer?.device
        m.pixelFormat = GlowRenderer.pixelFormat
        m.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        m.isOpaque = false
        m.framebufferOnly = true
        m.maximumDrawableCount = 2
        m.backgroundColor = .clear
        m.contentsScale = geo.scale
        m.drawableSize = fullSize
        win = w; metal = m
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        w.orderFrontRegardless()
    }

    private func dropWindow() {
        win?.orderOut(nil)
        win?.contentView = nil
        win = nil; metal = nil
    }

    func screenChanged() {
        guard let g = ScreenGeometry.main(), let screen = NSScreen.screens.first else { return }
        geo = g
        guard let win, let metal else { return }
        if win.frame != screen.frame { win.setFrame(screen.frame, display: false) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        metal.contentsScale = g.scale
        metal.drawableSize = fullSize
        CATransaction.commit()
    }

    private var fullSize: CGSize { CGSize(width: geo.size.width * geo.scale, height: geo.size.height * geo.scale) }
    private var frames = 0, wokeAt = 0.0, lastStep = 0.0

    /// Запустить отрисовку по кадрам (если ещё не идёт).
    func wake() {
        guard renderer != nil else { return }
        // сторож: отрисовка «идёт», но кадров нет больше 1.5 с (экран спал, сменился, окно потерялось) —
        // начинаем с чистого листа: новое окно и новая подписка на кадры, как при свежем запуске
        if link != nil, CACurrentMediaTime() - max(lastStep, wokeAt) > 1.5 {
            Log.write(String(format: "Свечение: кадры не шли %.0f с — пересоздаю окно", CACurrentMediaTime() - max(lastStep, wokeAt)))
            sleep()
        }
        if link == nil {
            frames = 0; wokeAt = CACurrentMediaTime()
            if win == nil { makeWindow() }
            guard let view = win?.contentView else { Log.write("Свечение: не удалось создать окно"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.link != nil, let w = self.win, !w.occlusionState.contains(.visible) else { return }
                Log.write("Свечение: окно не видно (спрятано: \(NSApp.isHidden), на этом столе: \(w.isOnActiveSpace)) — вывожу ещё раз")
                if NSApp.isHidden { NSApp.unhide(nil) }
                w.orderFrontRegardless()
            }
            if #available(macOS 14.0, *) {
                let l = view.displayLink(target: self, selector: #selector(step))
                l.add(to: .main, forMode: .common)
                link = l
            } else {
                let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.step() }
                RunLoop.main.add(t, forMode: .common)
                link = t
            }
        }
        updateRate()
    }

    private var lastOnlyPersistent: Bool?
    private func updateRate() {
        guard #available(macOS 14.0, *), let l = link as? CADisplayLink else { return }
        let slow = engine?.onlyPersistent ?? false
        guard slow != lastOnlyPersistent else { return }
        lastOnlyPersistent = slow
        l.preferredFrameRateRange = slow ? CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
                                         : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    }

    private func sleep() {
        if #available(macOS 14.0, *), let l = link as? CADisplayLink { l.invalidate() }
        (link as? Timer)?.invalidate()
        link = nil
        lastOnlyPersistent = nil
        let sec = CACurrentMediaTime() - wokeAt
        if sec > 0.5 { Log.write(String(format: "Свечение: %d кадров за %.1f с (%.0f к/с)", frames, sec, Double(frames) / sec)) }
        dropWindow()                                  // свечения нет — окна нет
        drewEmpty = true
    }

    @objc private func step() {
        lastStep = CACurrentMediaTime()
        guard let renderer, let engine else { return }
        let u = engine.uniforms(now: CACurrentMediaTime(), geo: geo)
        if u == nil && drewEmpty { sleep(); return }
        guard let drawable = metal?.nextDrawable(), let cb = renderer.queue.makeCommandBuffer() else { return }
        renderer.encode(u, into: drawable.texture, on: cb)
        cb.present(drawable)
        cb.commit()
        drewEmpty = (u == nil)
        frames += 1
        if u != nil { updateRate() }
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
        watchAdapter()
        watchKernel()
        poll()
        kernelCheck()          // запомнить начальное значение ядра (hasBattery уже известен)
    }

    /// Самый быстрый путь — ядро: пока блок питания подключён, у порта есть записи IOPortFeaturePowerSource
    /// («USB-PD», «Brick ID»); при отключении ядро удаляет их сразу (а контроллер батареи и сводка macOS
    /// ещё ~4 с говорят «от сети»). Разрешений не нужно. Только на Mac с батареей: у настольного Mac такие записи
    /// бывают у монитора или хаба с зарядкой, и их отключение — не «зарядка отключена».
    private var hasBattery = false
    private var srcPort: IONotificationPortRef?
    private var srcIters: [io_iterator_t] = []
    private func watchKernel() {
        guard let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        srcPort = p
        IONotificationPortSetDispatchQueue(p, .main)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let cb: IOServiceMatchingCallback = { ctx, it in
            while case let o = IOIteratorNext(it), o != 0 { IOObjectRelease(o) }
            guard let ctx else { return }
            let me = Unmanaged<Battery>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { me.kernelCheck() }   // записи уходят парой — ждём вторую
        }
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var it: io_iterator_t = 0
            if IOServiceAddMatchingNotification(p, type, IOServiceMatching("IOPortFeaturePowerSource"), cb, ctx, &it) == KERN_SUCCESS {
                while case let o = IOIteratorNext(it), o != 0 { IOObjectRelease(o) }   // «взвести» уведомление
                srcIters.append(it)
            }
        }
    }

    /// Каждый источник срабатывает только на смену СВОЕГО значения. Иначе отстающий источник (контроллер или
    /// сводка macOS ещё говорят «от батареи», когда ядро уже сказало «от сети») перебивал бы быстрый — отсюда
    /// было «сеть → батарея → сеть» и лишние анимации при каждом подключении.
    private var kernelAC: Bool?, adapterAC: Bool?, summaryAC: Bool?

    private func kernelCheck() {
        guard hasBattery else { return }
        if let u = simulatedUntil, Date() < u { return }
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPortFeaturePowerSource"), &it) == KERN_SUCCESS else { return }
        var n = 0
        while case let o = IOIteratorNext(it), o != 0 { n += 1; IOObjectRelease(o) }
        IOObjectRelease(it)
        let ac = n > 0
        defer { kernelAC = ac }
        guard let was = kernelAC, ac != was, ac != onAC else { return }
        update(ac: ac, percent: percent, fast: "ядро")
    }

    /// Быстрый путь: контроллер батареи (AppleSmartBattery) сообщает о кабеле сразу, а сводка питания macOS
    /// (IOPS) — с опозданием до пары секунд. Слушаем оба, срабатывает тот, кто раньше; второй уже ничего не меняет.
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private func watchAdapter() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = p
        adapterAC = IORegistryEntryCreateCFProperty(svc, "AppleRawExternalConnected" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
        IONotificationPortSetDispatchQueue(p, .main)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOServiceAddInterestNotification(p, svc, kIOGeneralInterest, { ctx, service, _, _ in
            guard let ctx else { return }
            let me = Unmanaged<Battery>.fromOpaque(ctx).takeUnretainedValue()
            let v = IORegistryEntryCreateCFProperty(service, "AppleRawExternalConnected" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Bool
            guard let ac = v else { return }
            let was = me.adapterAC
            me.adapterAC = ac
            guard let was, ac != was, ac != me.onAC else { return }
            if let u = me.simulatedUntil, Date() < u { return }
            me.update(ac: ac, percent: me.percent, fast: "контроллер")
        }, ctx, &notifier)
        IOObjectRelease(svc)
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
                    hasBattery = true
                }
            }
        }
        let was = summaryAC
        summaryAC = ac
        update(ac: (was == nil || ac != was) ? ac : onAC, percent: pct)
    }

    /// Отладка: притвориться, что Mac на батарее с заданным зарядом (на 20 секунд).
    func simulate(_ pct: Int) {
        simulatedUntil = Date().addingTimeInterval(20)
        onAC = false                                   // без эффекта «зарядка отключена»
        update(ac: false, percent: pct)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20.5) { [weak self] in
            self?.quietSourceChange = true             // и без «зарядка подключена» при возврате
            self?.summaryAC = nil                      // сводка должна вернуть настоящее состояние
            self?.poll()
        }
    }

    private var fastAt: Date?
    static func ms() -> String { String(format: ".%03d с", Int(Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1) * 1000)) }
    private func update(ac: Bool, percent pct: Int, fast: String? = nil) {
        if fast != nil { fastAt = Date() } else if let f = fastAt, ac == onAC {     // для журнала: насколько быстрый путь опередил
            fastAt = nil; Log.write(String(format: "Батарея: сводка macOS пришла на %.1f с позже", Date().timeIntervalSince(f)))
        }
        let changed = started && ac != onAC && !quietSourceChange
        quietSourceChange = false
        if !started || changed || pct != percent {
            Log.write("Батарея: \(pct)% \(ac ? "от сети" : "от батареи")\(changed ? " — источник сменился" : "")\(fast.map { " (сразу, \($0), \(Battery.ms()))" } ?? "")")
        }
        onAC = ac; percent = pct; started = true
        onChange?(changed)
    }
}

// HEAT-BEGIN (этот кусок проверяет tools/heat_test.sh)
/// Когда показывать нагрев. Ступени macOS: 0 норма, 1 «fair» (тёплый), 2 «serious», 3 «critical».
/// Тёплый 5 с → одно короткое свечение; «serious» 5 с → постоянное; норма 5 с → «остыл».
/// От повторов на границе: ступень должна продержаться, а после «остыл» — пауза 5 минут
/// (если Mac и после паузы тёплый — покажем). «serious» паузу обходит: это важно.
struct HeatLogic {
    enum Act { case warm, alarmOn, alarmOff, cool }
    static let hold = 5.0, alarmRelease = 30.0, pause = 300.0

    private(set) var level = 0
    private(set) var shown = false                  // о нагреве уже сказали — ждём остывания
    private(set) var alarm = false                  // горит постоянное свечение
    private var warmSince: Double?, calmSince: Double?, hotSince: Double?, mildSince: Double?
    private var lastCool = -Double.infinity

    mutating func set(_ l: Int, now: Double) {
        level = l
        warmSince = l >= 1 ? warmSince ?? now : nil
        calmSince = l >= 1 ? nil : calmSince ?? now
        hotSince = l >= 2 ? hotSince ?? now : nil
        mildSince = l >= 2 ? nil : mildSince ?? now
    }

    /// Ближайшее, что может случиться при нынешней ступени, и когда.
    var next: (act: Act, at: Double)? {
        if shown, let t = calmSince { return (.cool, t + Self.hold) }
        if !alarm, let t = hotSince { return (.alarmOn, t + Self.hold) }
        if alarm, let t = mildSince { return (.alarmOff, t + Self.alarmRelease) }
        if !shown, let t = warmSince { return (.warm, max(t + Self.hold, lastCool + Self.pause)) }
        return nil
    }

    mutating func step(now: Double) -> Act? {
        guard let n = next, now >= n.at else { return nil }
        switch n.act {
        case .warm: shown = true
        case .alarmOn: shown = true; alarm = true
        case .alarmOff: alarm = false
        case .cool: shown = false; alarm = false; lastCool = now
        }
        return n.act
    }
}
// HEAT-END

/// AirPods и другие Bluetooth-наушники — по смене устройства вывода звука (CoreAudio, разрешений не нужно).
final class AudioWatcher {
    enum Change { case connected, disconnected, away }
    var onChange: ((Change) -> Void)?
    private var current: AudioDeviceID = 0
    private var currentIsBT = false
    /// В ушах ли AirPods (из системного журнала); nil — не знаем (не AirPods или журнал недоступен).
    var inEar: (value: Bool, at: Date)?
    /// Последнее «владение» из журнала — для подтверждения через 0.8 с.
    private var owned: Bool?
    private var lastEmit = Date.distantPast
    private var lastKind: Change?
    /// Наушники сейчас «у Mac» (подключены и звук идёт сюда). Нужен, чтобы уход на iPhone показать один раз,
    /// а не на каждое новое видео на телефоне.
    private var withMac = false

    /// Одно физическое событие видно по нескольким признакам (вывод звука, владение) — показываем один раз.
    /// sure — точный признак (наушники появились/пропали в выводе звука): он перекрывает недавний показ,
    /// если тот был другим (например, «вернулись» по владению, а через 3 с их убрали в кейс).
    private func emit(_ c: Change, _ why: String, sure: Bool = false) {
        withMac = (c == .connected)
        let recent = Date().timeIntervalSince(lastEmit) <= 8
        guard !recent || (sure && c != lastKind) else { Log.write("Звук: \(why) — уже показано"); return }
        lastEmit = Date(); lastKind = c
        Log.write("Звук: \(why)")
        onChange?(c)
    }

    /// Из журнала: владение наушниками. yes→no — их забрало другое устройство, хотя Mac остался подключён
    /// (вывод звука при этом не меняется — «Moved to iPhone»). no→yes — вернулись на Mac.
    /// Ждём 0.8 с: при подключении система на миг пишет «no», потом «yes».
    func ownership(_ v: Bool) {
        owned = v
        guard v != withMac else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.owned == v, v != self.withMac else { return }
            self.emit(v ? .connected : .away, v ? "AirPods вернулись на этот Mac" : "AirPods ушли на другое устройство (владение)")
        }
    }

    /// iPhone заиграл в AirPods. Если наушники были у Mac и в ушах — значит, они ушли к телефону
    /// (так бывает, когда на Mac ничего не играет: «владения» у Mac нет, и вывод звука не меняется).
    func otherPlaying() {
        let ear = inEar.flatMap { Date().timeIntervalSince($0.at) < 3600 ? $0.value : nil }
        guard withMac, currentIsBT, ear != false else { return }
        emit(.away, "AirPods ушли на другое устройство (там началось воспроизведение)")
    }

    func start() {
        current = AudioWatcher.defaultOutput()
        currentIsBT = AudioWatcher.isBluetooth(current)
        withMac = currentIsBT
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
            emit(.connected, "Bluetooth-наушники подключены", sure: true)
        } else if prevBT {
            // Наушники остались в системе — звук просто ушёл (на iPhone или выбрали другой вывод).
            // Пропали из системы — их отключили или убрали в кейс.
            // Но AirPods при переходе на iPhone тоже пропадают из системы — тогда смотрим, были ли они в ушах:
            // в ушах → ушли на другое устройство; в кейсе или сняты → отключены.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                guard let self else { return }
                let still = AudioWatcher.devices().contains(prev)
                let ear = self.inEar.flatMap { Date().timeIntervalSince($0.at) < 3600 ? $0.value : nil }
                let away = still || ear == true
                if !still { self.owned = nil }        // наушники отключены — прежнее «владение» больше не в счёт
                self.emit(away ? .away : .disconnected, "Bluetooth-наушники \(away ? "ушли на другое устройство" : "отключены")"
                          + " (в системе: \(still ? "да" : "нет"), в ушах: \(ear.map { $0 ? "да" : "нет" } ?? "?"))", sure: true)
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

/// Фокусирование (в т.ч. «Сон», «Не беспокоить») — автоматически и без разрешений:
///  • в момент включения/выключения macOS переписывает ~/Library/DoNotDisturb/DB/Assertions.json —
///    о самом факте записи сообщает FSEvents (читать файл не нужно, доступ к диску не нужен);
///  • вкл. или выкл. — по ключу «NSStatusItem VisibleCC FocusModes» в настройках Пункта управления:
///    он = 1, пока Фокус включён (если значок Фокуса показывается «Когда активно» — так по умолчанию).
///    При включении ключ появляется сразу, при выключении пропадает с задержкой ~6 с.
/// Запасные пути: ссылки vunglow://focus/on|off из «Команд» и чтение файла, если есть Полный доступ к диску.
final class FocusWatcher: ObservableObject {
    @Published private(set) var fileAccessible = false
    var onChange: ((Bool) -> Void)?
    private var last: Bool?
    private var stream: FSEventStreamRef?
    private var debounce: DispatchWorkItem?
    private var verify: DispatchWorkItem?
    private let dir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/DoNotDisturb/DB")
    private var path: String { (dir as NSString).appendingPathComponent("Assertions.json") }

    func start() {
        last = readFile() ?? iconShown()
        Log.write("Фокус: слежу без разрешений, сейчас \(last == true ? "вкл" : "выкл")\(fileAccessible ? " (файл доступен)" : "")")
        watch()
    }

    /// Пришло из ссылки vunglow://focus/on|off или вычислено по событию.
    func set(_ on: Bool, source: String) {
        Log.write("Фокус: \(on ? "вкл" : "выкл") (\(source))")
        if last != on { onChange?(on) }
        last = on
    }

    private func watch() {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, n, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<FocusWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            if list.prefix(n).contains(where: { $0.hasSuffix("Assertions.json") }) { me.changed() }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [dir] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05, flags) else {
            Log.write("Фокус: не удалось следить за папкой режимов"); return
        }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    /// Одно переключение даёт несколько записей подряд — ждём, пока утихнет.
    private func changed() {
        debounce?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.decide(retry: true) }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    private func decide(retry: Bool) {
        if let on = readFile() { if last != on { set(on, source: "файл") }; return }
        if last != true {
            // было выключено: включение видно по ключу сразу (иногда — через долю секунды)
            if iconShown() { set(true, source: "система") }
            else if retry { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.decide(retry: false) } }
        } else {
            // было включено: ключ пропадает с опозданием, поэтому запись файла = выключение
            set(false, source: "система")
            verify?.cancel()
            let w = DispatchWorkItem { [weak self] in
                // ключ так и не пропал — это была смена одного режима на другой, Фокус всё ещё включён
                guard let self, self.last == false, self.iconShown() else { return }
                Log.write("Фокус: всё ещё вкл (сменился режим)")
                self.last = true
            }
            verify = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: w)
        }
    }

    /// Значок Фокуса показан в строке меню = Фокус включён.
    private func iconShown() -> Bool {
        let app = "com.apple.controlcenter" as CFString
        CFPreferencesAppSynchronize(app)
        var v = CFPreferencesCopyAppValue("NSStatusItem VisibleCC FocusModes" as CFString, app)
        if v == nil, #unavailable(macOS 26.0) {      // до macOS 26 ключ назывался так
            v = CFPreferencesCopyAppValue("NSStatusItem Visible FocusModes" as CFString, app)
        }
        return ((v as? NSNumber)?.intValue ?? 0) != 0
    }

    /// Точное состояние из файла — только если у приложения есть Полный доступ к диску.
    private func readFile() -> Bool? {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if fileAccessible { fileAccessible = false }
            return nil
        }
        if !fileAccessible { fileAccessible = true }
        let first = (json["data"] as? [[String: Any]])?.first
        return !((first?["storeAssertionRecords"] as? [Any]) ?? []).isEmpty
    }
}

/// Системный журнал — без разрешений, один процесс `log stream` с узким фильтром (фильтрует сам logd):
///  • уведомления (DESIGN.md §4а): ровно момент показа баннера и приложение-отправитель;
///    текст уведомления система скрывает (<private>), мы его и не видим. Скрытые Фокусом баннера не дают — и свечения нет;
///  • AirPods: в ушах они или в кейсе. Отличает «ушли на iPhone» (были в ушах) от «убрали в кейс» —
///    в обоих случаях macOS убирает наушники из системы, по списку устройств это не различить.
final class SystemLogWatcher {
    /// bundle id приложения, баннер которого только что показан.
    var onBanner: ((String) -> Void)?
    /// true — наушники в ушах (хотя бы один), false — в кейсе или сняты.
    var onInEar: ((Bool) -> Void)?
    /// «Владение» AirPods у этого Mac: false — их забрал iPhone/iPad (Mac остаётся подключён, звук уходит туда).
    var onOwnership: ((Bool) -> Void)?
    /// Другое устройство (iPhone) начало воспроизведение в AirPods — когда Mac молчит, наушники уходят к нему.
    var onOtherPlaying: (() -> Void)?
    /// Уведомление только что пришло (обычно за 0.05–3 с до баннера) — успеваем узнать цвета иконки.
    var onIncoming: ((String) -> Void)?
    static let predicate = "(process == \"NotificationCenter\" AND eventMessage CONTAINS \"displaying as banner\") OR "
        + "(process == \"usernotificationsd\" AND eventMessage CONTAINS \"Saving notification\" AND eventMessage CONTAINS \"shouldPresentAlert: YES\") OR "
        + "(process == \"audioaccessoryd\" AND (eventMessage CONTAINS \"CONNECTED STATE shows inEar\" OR "
        + "(eventMessage CONTAINS \"TipiTableEvent: Wx\" AND eventMessage CONTAINS \"IsMe yes\") OR "
        + "(eventMessage CONTAINS \"nearbyTipiScore2\" AND eventMessage CONTAINS \"-> Max\")))"
    private var proc: Process?
    private var buffer = Data()
    private var restarts = 0
    private var startedAt = Date()
    private var stopped = false

    func start() {
        stopped = false
        // если прошлый запуск vunGlow был прерван (сбой, принудительный выход), его слежение осталось без хозяина — убираем
        let clean = Process()
        clean.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        clean.arguments = ["-P", "1", "-f", "log stream --style ndjson --predicate .*displaying as banner"]
        try? clean.run(); clean.waitUntilExit()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        p.arguments = ["stream", "--style", "ndjson", "--predicate", SystemLogWatcher.predicate]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            DispatchQueue.main.async { self?.consume(d) }
        }
        p.terminationHandler = { [weak self] _ in
            out.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async { self?.died() }
        }
        do {
            try p.run()
            proc = p
            startedAt = Date()
            Log.write("Системный журнал: слежу за баннерами уведомлений и AirPods")
        } catch {
            Log.write("Системный журнал: не удалось запустить слежение (\(error.localizedDescription))")
        }
    }

    func stop() { stopped = true; proc?.terminate(); proc = nil }

    /// Процесс журнала завершился — перезапускаем с нарастающей паузой; после 5 неудач подряд сдаёмся.
    private func died() {
        proc = nil
        guard !stopped else { return }
        if Date().timeIntervalSince(startedAt) > 60 { restarts = 0 }   // долго работал (например, до сна) — это не «сбой подряд»
        restarts += 1
        guard restarts <= 5 else { Log.write("Системный журнал: слежение не работает на этом Mac — выключаю (уведомления не ловятся)"); return }
        let delay = Double(restarts * restarts) * 2
        Log.write("Системный журнал: слежение остановилось, перезапуск через \(Int(delay)) с")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.start() }
    }

    private func consume(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            handle(line)
        }
        if buffer.count > 1 << 20 { buffer.removeAll() }       // защита от мусора без переводов строк
    }

    private func handle(_ line: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let msg = obj["eventMessage"] as? String else { return }
        restarts = 0
        // ... SmartRouting CONNECTED STATE shows inEar: yes for device … primary:InEar secondary:InCase
        if msg.contains("CONNECTED STATE shows inEar") { onInEar?(msg.contains("inEar: yes")); return }
        // ... TipiTableEvent: Wx … TipiDevice <этот Mac> Conn Connected … IsMe yes LastPlay yes Ownership no …
        if msg.contains("TipiTableEvent: Wx"), msg.contains("IsMe yes"), msg.contains("Conn Connected") {
            if msg.contains("Ownership yes") { onOwnership?(true) } else if msg.contains("Ownership no") { onOwnership?(false) }
            return
        }
        // ... Setting nearbyTipiScore2 <адрес> Idle -> Max  (другое устройство заиграло в AirPods)
        if msg.contains("nearbyTipiScore2") { if msg.contains("-> Max") { onOtherPlaying?() }; return }
        // [com.viber] Saving notification 057D-8286: YES [ … shouldPresentAlert: YES … ]
        if msg.contains("Saving notification") {
            if msg.hasPrefix("["), let close = msg.firstIndex(of: "]") {
                let id = String(msg[msg.index(after: msg.startIndex)..<close])
                if !id.isEmpty, id != Bundle.main.bundleIdentifier { onIncoming?(id) }
            }
            return
        }
        guard msg.contains("displaying as banner") else { return }
        // Mac:    [com.example.App:978785AD][record: <NotificationRecord app:"com.example.App" …>] displaying as banner …
        // iPhone: [ru.tele2.selfcare:E4C088EF][record: nil] displaying as banner …   (уведомления с телефона)
        var app = ""
        if msg.hasPrefix("["), let colon = msg.firstIndex(of: ":"), let close = msg.firstIndex(of: "]"), colon < close {
            app = String(msg[msg.index(after: msg.startIndex)..<colon])
        } else if let r = msg.range(of: "app:\""), let end = msg[r.upperBound...].firstIndex(of: "\"") {
            app = String(msg[r.upperBound..<end])
        }
        guard !app.isEmpty, app != Bundle.main.bundleIdentifier else { return }
        onBanner?(app)
    }
}

/// Главный насыщенный цвет иконки приложения (DESIGN.md §4а). nil — иконка серая, берём цвета темы.
enum AppTint {
    /// bundle id → "#RRGGBB,#RRGGBB,…" (главные цвета иконки, по площади) или "-" (иконка серая / не нашли).
    /// Хранится между запусками. Ключ v2: раньше хранился один цвет — пересчитываем в несколько.
    private static var cache: [String: String] = UserDefaults.standard.dictionary(forKey: "appTintCache2") as? [String: String] ?? [:]
    private static var loading: Set<String> = []

    /// На иконке есть чёрный — рисуем его «вдавленной кнопкой», а не цветом перелива.
    static func ink(_ id: String) -> Bool { cache[id]?.contains("#000000") ?? false }

    /// Цвета, если уже известны (без вычислений) — движок спрашивает каждый кадр, пока ждёт App Store.
    static func cached(_ id: String) -> Pal4? {
        guard let v = cache[id], v != "-" else { return nil }
        let cs = v.split(separator: ",").compactMap { hexToRGB(String($0)) }
        return cs.isEmpty ? nil : palette(cs)
    }

    /// Цвета: приложение на этом Mac — сразу по иконке, приложение с iPhone — из кэша.
    static func of(_ id: String) -> Pal4? {
        if cache[id] != nil { return cached(id) }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        var rect = NSRect(x: 0, y: 0, width: 64, height: 64)
        let cs = NSWorkspace.shared.icon(forFile: url.path).cgImage(forProposedRect: &rect, context: nil, hints: nil).flatMap(colors)
        remember(id, cs)
        return cached(id)
    }

    /// Приложения нет на этом Mac (уведомление с iPhone) — один раз узнаём иконку в App Store по bundle id.
    /// В запросе только публичный идентификатор приложения; ответ запоминается навсегда.
    static func prefetch(_ id: String) {
        guard isBundleID(id), cache[id] == nil, !loading.contains(id) else { return }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil { _ = of(id); return }   // своё — сразу
        loading.insert(id)
        let region = Locale.current.region?.identifier.lowercased() ?? "us"
        lookup(id, countries: Array(Set([region, "us"])).sorted { a, _ in a == region })
    }

    /// Похоже на идентификатор приложения (com.example.App). Отладочная ссылка vunglow://debug/notify/<…> может прийти
    /// с любого сайта — в App Store и в кэш не уходит что попало.
    static func isBundleID(_ id: String) -> Bool {
        (3...155).contains(id.count) && id.contains(".")
            && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || ".-_".unicodeScalars.contains($0) }
    }

    private static func lookup(_ id: String, countries: [String]) {
        guard let country = countries.first,
              let q = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/lookup?bundleId=\(q)&country=\(country)") else { loading.remove(id); return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data else {                      // нет сети — не запоминаем «серый», спросим при следующем уведомлении
                DispatchQueue.main.async { loading.remove(id); Log.write("Цвет \(id): App Store недоступен, попробую позже") }
                return
            }
            let art = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0["results"] as? [[String: Any]])?.first }
                .flatMap { ($0["artworkUrl512"] ?? $0["artworkUrl100"] ?? $0["artworkUrl60"]) as? String }
                .flatMap(URL.init(string:))
            guard let art else {
                DispatchQueue.main.async {
                    if countries.count > 1 { lookup(id, countries: Array(countries.dropFirst())) }
                    else { loading.remove(id); remember(id, nil); Log.write("Цвет \(id): в App Store не нашёлся") }
                }
                return
            }
            URLSession.shared.dataTask(with: art) { img, _, _ in
                guard let img else { DispatchQueue.main.async { loading.remove(id) }; return }   // картинка не скачалась — позже
                let cs = NSImage(data: img).flatMap { im -> [RGB]? in
                    var r = NSRect(x: 0, y: 0, width: 128, height: 128)
                    return im.cgImage(forProposedRect: &r, context: nil, hints: nil).flatMap(colors)
                }
                DispatchQueue.main.async {
                    loading.remove(id); remember(id, cs)
                    Log.write("Цвет \(id): \(cs.map { $0.map(rgbToHex).joined(separator: " ") } ?? "серый — цвета темы") (App Store)")
                }
            }.resume()
        }.resume()
    }

    private static func remember(_ id: String, _ cs: [RGB]?) {
        cache[id] = cs.map { $0.map(rgbToHex).joined(separator: ",") } ?? "-"
        UserDefaults.standard.set(cache, forKey: "appTintCache2")
    }

    static let white: RGB = (240, 243, 250)
    static let black: RGB = (0, 0, 0)

    /// 4 оттенка для свечения из цветов иконки: у каждого приложения свой узнаваемый набор
    /// (Gmail — красный, синий, зелёный, жёлтый; Telegram — голубой и белый).
    static func palette(_ all: [RGB]) -> Pal4 {
        func lift(_ c: RGB) -> RGB { mixRGB(c, (255, 255, 255), 0.25) }
        let cs = all.filter { $0 != black }                  // чёрный — отдельным слоем («кнопка»), в перелив не идёт
        switch cs.count {
        case 0: return Classic.blue
        case 1: return fromOne(cs[0])
        case 2: return [cs[0], cs[1], lift(cs[0]), cs[1] == white ? cs[1] : lift(cs[1])]
        case 3: return [cs[0], cs[1], cs[2], cs[0] == white ? cs[1] : lift(cs[0])]
        default: return Array(cs.prefix(4))
        }
    }

    /// Главные цвета картинки по площади (до 4; DESIGN.md §4а). Белый — если его много (фон или знак), но не первым.
    /// nil — иконка серая/чёрно-белая, берём цвета темы.
    static func colors(_ cg: CGImage) -> [RGB]? {
        let S = 128                                             // тонкие акценты (полоска Bybit) не теряются
        guard let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: S * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: S, height: S))
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: S * S * 4)
        let B = 24                                              // корзины оттенка по 15°
        var sum = [RGB](repeating: (0, 0, 0), count: B), n = [Double](repeating: 0, count: B)
        var opaque = 0.0, whites = 0.0, blacks = 0.0
        for i in 0..<(S * S) {
            let a = Double(px[i * 4 + 3]) / 255
            guard a > 0.5 else { continue }
            opaque += 1
            let R = min(1, Double(px[i * 4]) / 255 / a), G = min(1, Double(px[i * 4 + 1]) / 255 / a), Bl = min(1, Double(px[i * 4 + 2]) / 255 / a)
            let mx = max(R, G, Bl), mn = min(R, G, Bl)
            let sat = mx > 0 ? (mx - mn) / mx : 0
            if sat < 0.12 && mx >= 0.85 { whites += 1; continue }
            if mx < 0.13 { blacks += 1; continue }
            guard sat >= 0.3, mx >= 0.25 else { continue }
            var h: Double
            if mx == R { h = (G - Bl) / (mx - mn) } else if mx == G { h = 2 + (Bl - R) / (mx - mn) } else { h = 4 + (R - G) / (mx - mn) }
            h = (h / 6).truncatingRemainder(dividingBy: 1); if h < 0 { h += 1 }
            let k = min(B - 1, Int(h * Double(B)))
            sum[k].r += R; sum[k].g += G; sum[k].b += Bl; n[k] += 1
        }
        guard opaque > 0 else { return nil }
        // пики: самая «весомая» корзина вместе с соседями — один цвет; и так до 4 цветов
        var found: [(c: RGB, w: Double)] = []
        while found.count < 4 {
            guard let top = n.indices.max(by: { n[$0] < n[$1] }), n[top] > 0 else { break }
            var c: RGB = (0, 0, 0), w = 0.0
            for d in -2...2 {                                    // ±30°: оттенки одного цвета — вместе
                let k = (top + d + B) % B
                c.r += sum[k].r; c.g += sum[k].g; c.b += sum[k].b; w += n[k]; n[k] = 0
            }
            // мелкие детали не в счёт; но единственный цветной акцент на чёрно-белой иконке (Bybit) — в счёт
            guard w >= (found.isEmpty ? 0.003 : 0.012) * opaque else { break }
            var col: RGB = (c.r / w * 255, c.g / w * 255, c.b / w * 255)
            let m = max(col.r, col.g, col.b)                    // среднее «сереет» — возвращаем яркость главному каналу
            if m > 0 { col = (col.r * 230 / m, col.g * 230 / m, col.b * 230 / m) }   // главный канал — 230: ярко, но не в белое
            found.append((col, w))
        }
        var cs = found.map(\.c)
        // белый и чёрный — тоже часть узнаваемости (Telegram, WhatsApp — белый; Bybit — чёрный, белый, оранжевый).
        // Чёрный свет рисуется настоящей тенью по краю: на светлом фоне — глубокий чёрный, на тёмном почти растворяется.
        // на почти чёрной иконке белый знак небольшой (Bybit), на белой — чёрный (ChatGPT)
        let hasWhite = whites >= (blacks > 0.5 * opaque ? 0.03 : 0.07) * opaque
        let hasBlack = blacks >= (whites > 0.5 * opaque ? 0.03 : 0.12) * opaque
        if cs.isEmpty {
            guard hasWhite else { return nil }                 // серая или совсем чёрная иконка — цвета темы
            return hasBlack ? [white, black] : nil             // чисто белая — тоже темой
        }
        if hasWhite && cs.count < 4 { cs.insert(white, at: 1) }     // четыре своих цвета (Gmail) важнее белого
        if hasBlack && cs.count < 4 { cs.append(black) }
        return cs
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

func swiftUIColor(_ c: RGB) -> Color { Color(.sRGB, red: c.r / 255, green: c.g / 255, blue: c.b / 255) }

/// Кружок из 4 оттенков (как свет течёт по контуру).
struct Swatch: View {
    let colors: Pal4
    var size: CGFloat = 26
    var body: some View {
        let cs = colors.map(swiftUIColor)
        Circle()
            .fill(AngularGradient(colors: cs + [cs[0]], center: .center))
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
    }
}

struct SliderRow: View {
    let title: String
    let icon: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: (Double) -> String
    var onEdit: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(title, systemImage: icon).font(.system(size: 13, weight: .medium))
                Spacer()
                Text(label(value)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, onEditingChanged: onEdit).controlSize(.small)
        }
    }
}

/// Строка события: значок, название, подпись про цвет, ▶, свой цвет, вкл/выкл.
struct EventRow: View {
    @ObservedObject var s = Settings.shared
    let group: EventGroup
    let title: String
    let icon: String
    @Binding var on: Bool
    let preview: () -> Void
    @State private var pending: DispatchWorkItem?

    private var colors: Pal4 { Colors.of(Effects.main(group)) }
    private var hasCustom: Bool { s.customColor(group) != nil }

    private var pick: Binding<Color> {
        Binding(get: { swiftUIColor(colors[0]) }, set: { c in
            guard let n = NSColor(c).usingColorSpace(.sRGB) else { return }
            s.custom[group.rawValue] = rgbToHex((Double(n.redComponent) * 255, Double(n.greenComponent) * 255, Double(n.blueComponent) * 255))
            // пока крутят цвет — не дёргаем анимацию на каждый шаг, показываем, когда остановились
            pending?.cancel()
            let w = DispatchWorkItem { preview() }
            pending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: w)
        })
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(swiftUIColor(colors[0]))
                .frame(width: 28, height: 28)
                .background(swiftUIColor(colors[0]).opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                HStack(spacing: 6) {
                    Text(Colors.caption(group)).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    if hasCustom {
                        Button(L("Сбросить", "Reset")) { s.custom[group.rawValue] = nil }
                            .buttonStyle(.plain).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.accentColor)
                    }
                }
            }
            Spacer()
            Button(action: preview) {
                Image(systemName: "play.fill").font(.system(size: 10, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help(L("Показать анимацию", "Show animation"))
            ZStack(alignment: .topTrailing) {
                Swatch(colors: colors, size: 22)
                    .overlay(ColorPicker("", selection: pick, supportsOpacity: false).labelsHidden().opacity(0.02))
                if hasCustom {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                        .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1)).offset(x: 2, y: -2)
                }
            }
            .help(L("Свой цвет", "Custom color"))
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
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                    Text(L("Фокус ловится сам. Если не срабатывает…", "Focus is detected automatically. Not working?"))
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
                    Text(L("Значок Фокуса в строке меню должен показываться «Когда активно»: Системные настройки → Пункт управления → Фокусирование. Так стоит по умолчанию.",
                           "The Focus icon must be set to show “When Active”: System Settings → Control Center → Focus. That is the default."))
                    Text(L("Или подключите через «Команды» — так тоже работает, без разрешений:",
                           "Or connect it via Shortcuts — also works without permissions:"))
                        .foregroundStyle(.secondary)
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
    private func times(_ v: Double) -> String { String(format: "×%.1f", v) }

    private func card<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(GlassCard())
    }

    /// Ползунок: пока держишь — эталонная анимация крутится по кругу и сразу меняется.
    private func slider(_ title: String, _ icon: String, _ v: Binding<Double>, _ r: ClosedRange<Double>,
                        _ label: @escaping (Double) -> String) -> some View {
        SliderRow(title: title, icon: icon, value: v, range: r, label: label,
                  onEdit: { e in e ? engine.beginLoop() : engine.endLoop() })
    }

    private var themes: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
            ForEach(Theme.allCases) { t in
                Button {
                    s.theme = t                         // свои цвета событий тема не трогает (DESIGN.md §7)
                    engine.play(Effects.charging(fromLow: false), force: true)
                } label: {
                    HStack(spacing: 7) {
                        Swatch(colors: t == .classic ? [Classic.red[0], Classic.green[0], Classic.blue[0], Classic.indigo[0]] : t.colors, size: 16)
                        Text(t.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(Color.primary.opacity(s.theme == t ? 0.12 : 0.04),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(s.theme == t ? Color.accentColor : .clear, lineWidth: 1.2))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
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
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(appName).font(.system(size: 16, weight: .semibold))
                    Text(L("Мягкий свет по краям экрана", "Soft light around your screen")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Text("by iamvun").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.top, 30)

            card(L("Тема", "Theme")) { themes }

            card(L("Свечение", "Glow")) {
                Toggle(isOn: $s.autoBrightness) {
                    Label(L("Авто-яркость по фону", "Auto brightness"), systemImage: "circle.lefthalf.filled").font(.system(size: 13, weight: .medium))
                }
                .toggleStyle(.switch).controlSize(.small)
                .onChanged(of: s.autoBrightness) { _ in engine.play(Effects.airpodsOn, force: true) }
                slider(L("Яркость", "Brightness"), "sun.max", $s.gain, 0.3...1.4, pct)
                slider(L("Насыщенность на тёмном", "Saturation on dark"), "drop", $s.satDark, 0.8...1.8, pct)
                slider(L("Толщина", "Thickness"), "square.dashed", $s.thick, 0.5...2, pct)
                slider(L("Ореол", "Halo"), "sparkle", $s.bloom, 0.3...2, pct)
                slider(L("Яркость сверху", "Top edge"), "menubar.rectangle", $s.top, 0.2...1, pct)
            }

            card(L("Движение", "Motion")) {
                slider(L("Длительность", "Duration"), "timer", $s.durationScale, 0.7...1.6, times)
            }

            card(L("События", "Events")) {
                EventRow(group: .battery, title: L("Низкий заряд", "Low battery"), icon: "battery.25", on: $s.onBattery) { play(.battery) }
                EventRow(group: .charging, title: L("Зарядка", "Charging"), icon: "bolt.fill", on: $s.onCharging) { play(.charging) }
                EventRow(group: .airpods, title: "AirPods", icon: "airpods", on: $s.onAirPods) { play(.airpods) }
                EventRow(group: .heat, title: L("Перегрев", "Overheating"), icon: "thermometer.medium", on: $s.onHeat) { play(.heat) }
                EventRow(group: .focus, title: L("Фокусирование", "Focus"), icon: "moon.fill", on: $s.onFocus) { play(.focus) }
                EventRow(group: .notify, title: L("Уведомления", "Notifications"), icon: "bell.badge.fill", on: $s.onNotify) { play(.notify) }
                if !s.custom.isEmpty {
                    Button(L("Сбросить все цвета к теме", "Reset all colors to theme")) { s.custom = [:] }
                        .controlSize(.small)
                }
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
                Button(L("Сбросить", "Reset")) { s.resetLook() }.controlSize(.small)
                    .help(L("Вернуть яркость, толщину и движение к стандартным", "Reset glow and motion to defaults"))
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .frame(width: 390)
    }

    private func play(_ g: EventGroup) {
        engine.play(Effects.preview(g), force: true)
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
            guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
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
    let notifications = SystemLogWatcher()
    private var lastBanner: (app: String, at: Date)?
    let settingsWindow = SettingsWindow()
    var statusItem: NSStatusItem!
    var heat: Effect? = nil                         // постоянное свечение перегрева
    private var heatLogic = HeatLogic()
    private var heatCheck: DispatchWorkItem?
    private var heatSimEnd: DispatchWorkItem?
    private var heatSimulated: Int?                 // отладка: притвориться, что Mac на этой ступени
    var announced = Set<Int>()                      // о каких порогах (15, 10) уже предупредили с последней зарядки
    var quietUntil = Date().addingTimeInterval(3)   // тишина после запуска и пробуждения
    var activity: NSObjectProtocol?
    var bag = Set<AnyCancellable>()

    func applicationWillTerminate(_ n: Notification) { notifications.stop() }

    /// Приложение, которое было впереди до нас (чтобы вернуть ему фокус после ссылки vunglow://).
    private var previousApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ n: Notification) {
        Log.write("— \(appName) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") запущен —")
        replaceOtherCopies()
        // не даём macOS усыплять приложение (App Nap), иначе события и анимации запаздывают
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                         reason: "vunGlow listens for system events")
        setupMenu()
        engine.backdrop.start()
        previousApp = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  a.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            self?.previousApp = a
        }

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
        notifications.onBanner = { [weak self] app in
            guard let self, Date() > self.quietUntil, Settings.shared.onNotify else { return }
            self.banner(app)
        }
        UserDefaults.standard.removeObject(forKey: "appTintCache")     // старый кэш (один цвет) — теперь appTintCache2
        notifications.onIncoming = { app in
            guard Settings.shared.onNotify else { return }
            AppTint.prefetch(app)
        }
        notifications.onInEar = { [weak self] v in
            guard let self, self.audio.inEar?.value != v else { self?.audio.inEar?.at = Date(); return }
            Log.write("AirPods: \(v ? "в ушах" : "в кейсе или сняты")")
            self.audio.inEar = (v, Date())
        }
        notifications.onOwnership = { [weak self] v in self?.audio.ownership(v) }
        notifications.onOtherPlaying = { [weak self] in self?.audio.otherPlaying() }
        notifications.start()

        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.thermalChanged()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.engine.overlay.screenChanged()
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
        _ = Settings.shared                             // настройки прочитаны — знаем, первый ли это запуск
        if Settings.firstRun { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.welcome() } }
        else if launchedByHand { openSettings() }
    }

    /// Нажали на иконку приложения (Программы, Spotlight, Dock), а оно уже работает — открываем настройки.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    /// Запустил человек, а не система: не автозапуск при входе, не ссылка vunglow:// и не ./build.sh.
    private var openedByLink = false
    private var launchedAtLogin = false
    private var launchedByHand: Bool {
        if openedByLink || launchedAtLogin || CommandLine.arguments.contains("--background") { return false }
        // запасной признак автозапуска: он включён, а в систему вошли меньше двух минут назад (по запуску Dock)
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.launchDate
        if SMAppService.mainApp.status == .enabled, let dock, Date().timeIntervalSince(dock) < 120 { return false }
        return true
    }
    func applicationWillFinishLaunching(_ n: Notification) {
        let e = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = e?.eventID == AEEventID(kAEOpenApplication)
            && e?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    /// Первый запуск: значок в строке меню легко не заметить (а за вырезом — и не увидеть), поэтому один раз
    /// открываем настройки и показываем свечение.
    private func welcome() {
        Log.write("Первый запуск — приветствие")
        openSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.engine.play(Effects.airpodsOn, force: true) }
    }

    /// Уже работает другая копия vunGlow (запустили из «Загрузок», потом из «Программ», или поставили новую версию
    /// поверх работающей) — иначе было бы два значка в строке меню и двойное свечение. Остаётся последняя запущенная.
    private func replaceOtherCopies() {
        let me = NSRunningApplication.current
        let myStart = me.launchDate ?? Date()
        // закрываем только тех, кто запущен раньше нас: две копии, запущенные одновременно, не закроют друг друга
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { o in
                guard o.processIdentifier != me.processIdentifier else { return false }
                let t = o.launchDate ?? .distantPast
                return t < myStart || (t == myStart && o.processIdentifier < me.processIdentifier)
            }
        for o in others {
            Log.write("Уже работала другая копия (\(o.bundleURL?.path ?? "?")) — закрываю её")
            o.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if !o.isTerminated { o.forceTerminate() } }
        }
    }

    // MARK: Ссылки vunglow:// (для «Команд»)

    func application(_ application: NSApplication, open urls: [URL]) {
        openedByLink = true
        for url in urls { handle(url) }
        // ссылка «будит» приложение и забирает фокус у текущего окна — возвращаем фокус тому, кто был впереди.
        // Не прячем приложение (NSApp.hide): у спрятанного macOS не показывает окно свечения.
        if !settingsWindow.isVisible, NSApp.isActive { previousApp?.activate() }
    }

    private func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "vunglow" else { return }
        let host = url.host?.lowercased() ?? ""
        let arg = url.pathComponents.dropFirst().first?.lowercased() ?? ""
        Log.write("Ссылка: \(url.absoluteString.prefix(200))")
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
            // vunglow://debug/heat/1 — притвориться, что Mac нагрет (0–3); vunglow://debug/heat/off — вернуть настоящее
            if parts.count == 2, parts[0] == "heat" {
                heatSimulated = Int(parts[1]).flatMap { (0...3).contains($0) ? $0 : nil }
                Log.write("Отладка: нагрев \(heatSimulated.map(String.init) ?? "настоящий")")
                thermalChanged()
                heatSimEnd?.cancel()                // ссылку можно открыть и с сайта — имитация сама кончается через минуту
                let w = DispatchWorkItem { [weak self] in self?.heatSimulated = nil; self?.thermalChanged() }
                heatSimEnd = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: w)
            }
            if parts.first == "capture" {
                Overlay.capturableUntil = Date().addingTimeInterval(60)
                Log.write("Отладка: свечение можно снимать скриншотом 60 с")
            }
            // vunglow://debug/notify/ru.keepcoder.Telegram или vunglow://debug/notify/25D366 — как настоящее уведомление
            if parts.count == 2, parts[0] == "notify" {
                Log.write("Отладка: уведомление \(parts[1])")
                // несколько цветов через запятую: vunglow://debug/notify/EA4335,4285F4,34A853,FBBC05
                let hexes = parts[1].split(separator: ",").compactMap { hexToRGB(String($0)) }
                banner(parts[1], tint: hexes.isEmpty ? nil : AppTint.palette(hexes),
                       ink: hexes.isEmpty ? nil : hexes.contains { $0 == AppTint.black }, delay: 0)
            }
        default: break
        }
    }

    // MARK: События

    /// Баннер уведомления: полное «тук» или короткий повтор (то же приложение < 10 с), цветом иконки приложения.
    /// delay — системный журнал отмечает баннер чуть раньше, чем он начинает выезжать: ждём, чтобы «тук»
    /// совпал с моментом, когда баннер встаёт на место. Подстраивается: defaults write com.iamvun.vunglow notifyDelay 0.05
    func banner(_ app: String, tint: Pal4? = nil, ink: Bool? = nil, delay: Double? = nil) {
        let again = lastBanner.map { $0.app == app && Date().timeIntervalSince($0.at) < 10 } ?? false
        lastBanner = (app, Date())
        if tint == nil { AppTint.prefetch(app) }       // приложение с iPhone — цвет иконки из App Store (пока ждём)
        let wait = delay ?? UserDefaults.standard.double(forKey: "notifyDelay")
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, wait)) { [weak self] in
            let tint = tint ?? AppTint.of(app)
            Log.write("Уведомление: \(app)\(again ? " (повтор)" : "")\(tint == nil ? " · цвета темы" : "")")
            let who = tint == nil ? app : nil           // цвета ещё не пришли — движок подхватит их на лету
            var fx = again ? Effects.notificationRepeat(tint: tint, app: who) : Effects.notification(tint: tint, app: who)
            fx.ink = ink ?? AppTint.ink(app)
            self?.engine.play(fx, force: true)
        }
    }

    /// Дребезг разъёма: при подключении (слабая зарядка, неплотный кабель, переговоры USB-C) Mac может
    /// десяток раз за полминуты переключаться «сеть ↔ батарея». Первую смену показываем сразу, а если за ней
    /// почти сразу (≤0.8 с) идут ещё — это дребезг: ждём 1 с тишины и показываем итог, если он другой.
    /// Окно короткое, чтобы быстрое «вынул-вставил» руками не ждало (2.5 с уже глотало такие действия).
    private var lastSourceFlip = Date.distantPast
    private var shownAC: Bool?
    private var settleWork: DispatchWorkItem?

    private func showSource() {
        shownAC = battery.onAC
        engine.play(battery.onAC ? Effects.charging(fromLow: battery.percent <= 15) : Effects.unplugged)
    }

    func batteryChanged(sourceChanged: Bool) {
        if sourceChanged {
            let bouncing = Date().timeIntervalSince(lastSourceFlip) < 0.8
            lastSourceFlip = Date()
            settleWork?.cancel()
            if !bouncing {
                showSource()
            } else {
                let w = DispatchWorkItem { [weak self] in
                    guard let self, self.shownAC != self.battery.onAC else { return }
                    Log.write("Батарея: питание успокоилось — \(self.battery.onAC ? "от сети" : "от батареи")")
                    self.showSource()
                }
                settleWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
            }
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

    /// Ступень нагрева сменилась (или подошёл срок проверки) — решает HeatLogic.
    func thermalChanged() {
        let names = ["норма", "тёплый (fair)", "горячий (serious)", "критический (critical)"]
        let level = heatSimulated ?? ProcessInfo.processInfo.thermalState.rawValue
        let now = CACurrentMediaTime()
        if level != heatLogic.level { Log.write("Нагрев: ступень — \(names[min(level, 3)])") }
        heatLogic.set(level, now: now)
        while let act = heatLogic.step(now: now) {
            switch act {
            case .warm: Log.write("Нагрев: показываю один раз"); engine.play(Effects.hot)
            case .alarmOn: Log.write("Нагрев: горячо — постоянное свечение"); heat = Effects.hot
            case .alarmOff: Log.write("Нагрев: уже не горячо — гашу"); heat = nil
            case .cool: Log.write("Нагрев: остыл"); engine.play(Effects.cool); heat = nil
            }
        }
        refreshPersistent()
        heatCheck?.cancel()
        guard let n = heatLogic.next else { return }
        let w = DispatchWorkItem { [weak self] in self?.thermalChanged() }
        heatCheck = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, n.at - now + 0.05), execute: w)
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
        dsub.addItem(.separator())
        let info = Bundle.main.infoDictionary
        dsub.addItem(NSMenuItem(title: "\(appName) \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))",
                                action: nil, keyEquivalent: ""))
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

#if GLOW_TEST
RenderTest.run()
#else
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
#endif
