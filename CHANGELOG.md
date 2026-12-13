# Changelog

## 0.3.0 — 2026-12-13
First public release.

- **Notifications glow in all the colors of the app’s icon** — up to four, plus white and a deep black
  (Gmail: red, blue, green, yellow; Telegram: blue and white; Bybit: orange, white, black). Every app gets its own look.
- iPhone app colors are fetched the moment the notification arrives (before the banner); if the App Store answers later,
  the glow flows from theme colors into the app’s colors mid-animation instead of waiting for the next notification.
- Fix: window screenshots (⌘⇧4 then Space, or ⌘⇧5 → Window) work again — the glow window now leaves the screen when idle.
- Charger connect/disconnect (MagSafe and USB-C) shows instantly — read straight from the kernel instead of waiting ~4 s for macOS.
- Fix: the glow could stop appearing after hours of uptime or sleep — a fresh glow window is now made for every animation.
- Runs on macOS 13+ and on Intel Macs (the build previously required the newest macOS and Apple Silicon).
- Launching a second copy (e.g. from Downloads and then from Applications) replaces the first instead of doubling the glow.
- Overheating now reacts earlier: one short warm glow once the Mac has been warm for 5 s; the constant glow is kept for real
  overheating. No repeats when the temperature hovers around the threshold.
- Never asks for folder access: wallpapers in Downloads, Desktop or Documents are no longer opened for auto brightness.
- Charger: no repeated animations while plugging in.
- The very first launch says hello: one glow and the settings window.
- Opening vunGlow from Applications, Spotlight or the Dock shows its settings.
- New app icon: the icon itself is a glowing screen with a notch.
- Focus detection also looks for the icon key used before macOS 26.
- **Focus is detected automatically** — no Shortcuts automation, no permissions (Shortcuts links still work as a fallback).
- **New event: notifications.** A tap at the top right, in sync with the banner, colored like the sending app’s icon;
  a small tap for repeats from the same app. No permissions; the notification text is never read.
- iPhone notifications shown on the Mac glow too, colored like the iPhone app (icon looked up once in the App Store).
- AirPods moving to iPhone is detected even when the Mac is silent; returning to the Mac shows the connect glow.
  “Moved to iPhone” drifts two lights down the sides to the bottom; putting them in the case pulls the light into the ears.
- Every glow fades in softly (no flash at the start); a new event fades the previous one out instead of cutting it.
- Fixes: putting AirPods in the case right after they return to the Mac now shows the disconnect glow;
  iPhone app colors are retried later if the Mac was offline (instead of falling back to theme colors forever).
- Idle: 0% CPU, ~15 MB memory.
- Settings: removed the “Press effect” switch — the press is part of every animation now.

## 0.2.0 — 2026-12-07
- Renamed EdgeGlow → **vunGlow**. Settings are migrated automatically.
- **No system permissions needed:**
  - AirPods & headphones are detected via the audio output device (no Bluetooth permission);
  - Focus works through a Shortcuts automation and `vunglow://focus/on|off` links (no Full Disk Access);
  - auto brightness uses your wallpaper and light/dark mode (no Screen Recording).
- **New look:** the glow is drawn by a Metal shader — flowing colors, a crisp edge, and a “press” animation for every event.
  Six themes, custom color per event, duration slider, saturation & halo settings.
- Adapts to any screen size (13" and 15" MacBook Air, MacBook Pro, external displays) automatically.
- New event: AirPods moved to another device (e.g. iPhone).
- Low-battery warnings: fire once per threshold until you charge, and are never too dim to notice.
- Sliders preview the glow live while dragging.
- Idle: 0% CPU/GPU (was ~1%), 67 MB memory (was ~100).
- English interface (follows the system language; Russian stays).
- App icon, debug menu (simulate battery, open log), log file in `~/Library/Logs/vunGlow.log`.
- `vunglow://play/<effect>` links to trigger any glow from Shortcuts.

## 0.1.0
- First version (EdgeGlow).
