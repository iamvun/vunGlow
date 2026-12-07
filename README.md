<p align="center">
  <img src="docs/icon.png" width="128" alt="vunGlow icon">
</p>

<h1 align="center">vunGlow</h1>
<p align="center">Soft light around your Mac's screen when something happens.<br>
A tiny menu bar app · macOS 13+ · free & open source</p>

<!-- Demo: put a short screen recording here, e.g. docs/demo.gif or a YouTube link -->

**[Русская версия ниже ↓](#русский)**

## What it does

vunGlow shows a gentle, Apple‑style glow along the edges of your screen for system events:

| Event | Glow |
|---|---|
| Battery 15% / 10% | soft red wave (10% is a bit stronger) |
| Battery 5% | calm red pulse until you plug in |
| Charger connected / disconnected | green wave / quiet silver wave |
| AirPods & Bluetooth headphones | blue wave on connect, grey on disconnect, pale blue when they move to another device |
| Overheating | warm orange haze, turning blue when the Mac cools down |
| Focus on / off | indigo glow / warm dawn |

The glow flows around the camera notch, never blocks clicks, and doesn't appear in screenshots or screen recordings. If “Reduce motion” is on, the wave stays calm.

**No permissions.** vunGlow doesn't ask for Screen Recording, Bluetooth or Full Disk Access.

## Install

1. Download `vunGlow-x.y.z.zip` from [Releases](../../releases) and unzip it.
2. Move **vunGlow.app** to **Applications** and open it.
3. The first time, macOS will say it can't verify the developer (the app isn't notarized; that costs $99/year).
   Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

The icon appears in the menu bar. Try **Show animation** to see every effect.

### Build from source

Needs Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/iamvun/vunGlow.git
cd vunGlow
./build.sh
```

## Focus (optional, one‑time setup)

macOS has no public way for apps to see Focus, so vunGlow uses a Shortcuts automation:

1. Open **Shortcuts → Automation → + → Focus**.
2. Pick a Focus, choose **When Turning On**, set **Run Immediately**.
3. Add the **Open URLs** action with `vunglow://focus/on`.
4. Do the same for **When Turning Off** with `vunglow://focus/off`.

The same steps (with copy buttons) are in vunGlow's settings.

### Links for your own shortcuts

| Link | What it does |
|---|---|
| `vunglow://focus/on`, `vunglow://focus/off` | Focus glow |
| `vunglow://play/<effect>` | play any glow: `b15`, `b10`, `b5`, `chg`, `unplug`, `apOn`, `apOff`, `apAway`, `hot`, `cool`, `focusOn`, `focusOff` |
| `vunglow://settings` | open settings |

## Settings

Brightness (with auto mode for light/dark backgrounds), thickness, wave, top edge, fade‑in softness, speed, soft pulse, and which events to show. Every slider previews the glow live.

## Privacy

vunGlow works fully offline. It collects nothing and sends nothing. A small local log is kept at `~/Library/Logs/vunGlow.log` to help with troubleshooting.

## License

[MIT](LICENSE) · made by [iamvun](https://www.youtube.com/@iamvun)

---

## Русский

**vunGlow** — маленькое приложение для строки меню: мягкое свечение по краям экрана Mac на системные события — низкий заряд (15/10/5%), зарядка, AirPods, перегрев, Фокусирование. Свечение обтекает вырез камеры, не мешает кликам и не попадает в скриншоты и запись экрана. **Никаких системных разрешений.**

### Установка

1. Скачайте `vunGlow-x.y.z.zip` в разделе [Releases](../../releases) и распакуйте.
2. Перенесите **vunGlow.app** в **Программы** и откройте.
3. При первом запуске macOS скажет, что не может проверить разработчика (приложение не нотаризовано).
   Откройте **Системные настройки → Конфиденциальность и безопасность**, пролистайте вниз и нажмите **«Всё равно открыть»**.

### Фокусирование (по желанию, один раз)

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
