<p align="center">
  <img src="docs/icon.png" width="128" alt="vunGlow icon">
</p>

<h1 align="center">vunGlow</h1>
<p align="center">Soft light around your Mac's screen when something happens.<br>
A tiny menu bar app · macOS 13+ · free & open source</p>

<!-- Demo: put a short screen recording here, e.g. docs/demo.gif or a YouTube link -->

**[Русская версия ниже ↓](#русский)**

## What it does

vunGlow shows a living, Apple‑style glow along the edges of your screen. Colors flow like paint in water, and every event “presses” the edge in its own spot — like the volume buttons on an iPhone — then spreads from there:

| Event | Animation |
|---|---|
| AirPods connected | two soft taps at the “ears” (middle of the side edges), then the light spreads around |
| AirPods disconnected / moved to iPhone | light gathers to the ears / drifts down to the bottom and fades |
| Charger connected / disconnected | a press at the left edge (where the ports are), color spreads both ways / light pulls back to the port |
| Battery 15% / 10% / 5% | the whole edge presses once / twice / a calm heartbeat until you plug in |
| Overheating | a quiet warm haze; a cool blue wash from the top when the Mac cools down |
| Focus on / off | dusk from the top / morning from the bottom |
| Notification | a tap at the top right, right when the banner lands — in all the colors of the app’s icon (Gmail: red, blue, green, yellow; Bybit: orange, white and a deep black), so you know the app by its glow; a small tap for repeats |

Six themes — Classic, Radiance, Aurora, Sunset, Neon, Pastel — or your own color for any event. Low battery and overheating always stay warm so you never miss them.

The glow wraps around the camera notch, adapts to any Mac screen size automatically, never blocks clicks, and doesn't appear in screenshots or screen recordings. It is drawn by a Metal shader only while an event plays — at rest vunGlow uses 0% CPU and GPU. With “Reduce motion” on, colors stop flowing and only the brightness changes.

**No permissions.** vunGlow doesn't ask for Screen Recording, Bluetooth or Full Disk Access.

## Install

1. Download `vunGlow-x.y.z.zip` from [Releases](../../releases) and unzip it.
2. Move **vunGlow.app** to **Applications** and open it.
3. The first time, macOS will say it can't verify the developer (the app isn't notarized; that costs $99/year).
   Click **Done**, open **System Settings → Privacy & Security**, scroll down, click **Open Anyway** and confirm with your password.

The icon appears in the menu bar. Try **Show animation** to see every effect.

### Build from source

Needs Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/iamvun/vunGlow.git
cd vunGlow
./build.sh
```

## Focus and notifications

Both are detected automatically, without permissions:
- **Focus** — vunGlow notices when macOS rewrites its Focus file and checks the Focus icon in the menu bar.
  Keep **System Settings → Control Center → Focus** on **Show When Active** (the default).
- **Notifications** — vunGlow watches the system log for the moment a banner is shown and which app sent it.
  The notification text is hidden by macOS and never seen by vunGlow. Notifications silenced by Focus don't glow.
  iPhone notifications (shown on your Mac) glow too. To color them like the iPhone app, vunGlow looks up the app's icon
  in the App Store once — only the public app ID is sent — and remembers the color.

If Focus doesn't trigger on your Mac, connect it with a Shortcuts automation instead:

1. Open **Shortcuts → Automation → + → Focus**.
2. Pick a Focus, choose **When Turning On**, set **Run Immediately**.
3. Add the **Open URLs** action with `vunglow://focus/on`.
4. Do the same for **When Turning Off** with `vunglow://focus/off`.

The same steps (with copy buttons) are in vunGlow's settings.

### Links for your own shortcuts

| Link | What it does |
|---|---|
| `vunglow://focus/on`, `vunglow://focus/off` | Focus glow |
| `vunglow://play/<effect>` | play any glow: `b15`, `b10`, `b5`, `chg`, `unplug`, `apOn`, `apOff`, `apAway`, `hot`, `cool`, `focusOn`, `focusOff`, `notif`, `notifRep` |
| `vunglow://settings` | open settings |

## Settings

Theme, brightness (with auto mode for light/dark backgrounds), saturation on dark, thickness, halo, top edge, duration, a custom color per event, and which events to show. Drag any slider and the glow previews live.

## Privacy

vunGlow collects nothing and has no analytics. Its only network request: to color an iPhone notification, it looks up that app's icon in the App Store once (only the public app ID, like `com.viber`, is sent). Everything else works offline. A small local log is kept at `~/Library/Logs/vunGlow.log` to help with troubleshooting.

## License

[MIT](LICENSE) · made by [iamvun](https://www.youtube.com/@iamvun)

---

## Русский

**vunGlow** — маленькое приложение для строки меню: живое свечение по краям экрана Mac на системные события — низкий заряд (15/10/5%), зарядка, AirPods, перегрев, Фокусирование, уведомления (всеми цветами иконки приложения — узнаёте приложение по свету). Цвета текут, как краска в воде, а каждое событие «нажимает» на край экрана в своём месте. Шесть тем или свой цвет для каждого события; размер экрана подхватывается автоматически. Свечение обтекает вырез камеры, не мешает кликам и не попадает в скриншоты и запись экрана. **Никаких системных разрешений.**

### Установка

1. Скачайте `vunGlow-x.y.z.zip` в разделе [Releases](../../releases) и распакуйте.
2. Перенесите **vunGlow.app** в **Программы** и откройте.
3. При первом запуске macOS скажет, что не может проверить разработчика (приложение не нотаризовано).
   Нажмите **«Готово»**, откройте **Системные настройки → Конфиденциальность и безопасность**, пролистайте вниз, нажмите **«Всё равно открыть»** и подтвердите паролем.

### Фокусирование и уведомления

Ловятся сами, без разрешений. Для Фокуса значок в «Пункт управления → Фокусирование» должен показываться «Когда активно» (так по умолчанию). Текст уведомлений vunGlow не видит — только момент показа баннера и приложение. Уведомления с iPhone тоже светятся; чтобы взять цвет иконки iPhone-приложения, vunGlow один раз запрашивает её в App Store (отправляется только публичный идентификатор приложения) и запоминает цвета.

Если Фокус не срабатывает, подключите его через «Команды»:

1. «Команды» → «Автоматизация» → «+» → «Фокусирование».
2. Выберите режим, «Когда включается», включите «Запускать сразу».
3. Действие «Открыть URL»: `vunglow://focus/on`.
4. То же для «Когда выключается»: `vunglow://focus/off`.

Пошаговая инструкция с кнопками «Копировать» есть в настройках vunGlow.

### Сборка из исходников

```bash
git clone https://github.com/iamvun/vunGlow.git && cd vunGlow && ./build.sh
```

Лицензия MIT · автор — [iamvun](https://www.youtube.com/@iamvun)
