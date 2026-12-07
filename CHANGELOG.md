# Changelog

## 0.2.0 — 2026-12-07
- Renamed EdgeGlow → **vunGlow**. Settings are migrated automatically.
- **No system permissions needed:**
  - AirPods & headphones are detected via the audio output device (no Bluetooth permission);
  - Focus works through a Shortcuts automation and `vunglow://focus/on|off` links (no Full Disk Access);
  - auto brightness uses your wallpaper and light/dark mode (no Screen Recording).
- New event: AirPods moved to another device (e.g. iPhone).
- Low-battery warnings: fire once per threshold until you charge, and are never too dim to notice.
- Sliders update the glow live while dragging.
- Idle CPU ~0% (was ~1%), less memory.
- English interface (follows the system language; Russian stays).
- App icon, debug menu (simulate battery, open log), log file in `~/Library/Logs/vunGlow.log`.
- `vunglow://play/<effect>` links to trigger any glow from Shortcuts.

## 0.1.0
- First version (EdgeGlow).
