# Changelog

## 1.1.1 — 2026-12-10

- **Opens without a security prompt:** SiliconPulse is now signed with a Developer ID and notarized by Apple, so macOS opens it straight from Applications. You no longer need to click Open Anyway in System Settings › Privacy & Security.

## 1.1.0 — 2026-12-09

A new look and a lighter footprint in the background.

- **New icon:** a flat ink tile with the silicon die and its pulse, ending on a coral full stop. The menu bar and in-app mark match it.
- **New design:** SiliconPulse now follows the Vlyntro style: ink on warm paper, outlined cards, rounded buttons and a coral full stop on titles. Titles use Parkinsans and everything else Manrope, both bundled with the app, so nothing is downloaded. Labels are in sentence case, and status colors are calmer.
- **Quieter in the background:** with only the menu bar showing, SiliconPulse samples every 5 s (10 s when the menu bar shows just the icon), and every 15 s while the displays sleep. Everything is sampled again as soon as the Mac wakes.
- **Follows your models:** with the window closed it looks for runners every 30 s when none are running, every 15 s once one is up and every 10 s while a model is generating.
- **Skips work nobody sees:** per-process GPU accounting and the inspector's file and socket scans pause while nothing shows them, and checks of the runners' default ports back off to every 240 s while nothing answers. Refresh AI Detection (⇧⌘R) checks everything at once.
- **Just as accurate:** rates are counters divided by elapsed time, so a slower pace means fewer chart points, not less accurate values.
- **Diagnostics** in Settings counts the work skipped and shows the AI activity level.
- The Settings note on background sampling now gives the current intervals.

## 1.0.0 — 2026-10-20

The first release of SiliconPulse, a native macOS monitor for Apple Silicon and local AI workloads.

- **Overview:** the Mac's state at a glance. CPU, GPU and unified memory with live charts; memory pressure, thermal state and swap; the active local model; and the busiest processes.
- **Local AI:** detects oMLX, Ollama, LM Studio, llama.cpp, MLX and OpenAI-compatible servers on this Mac. It shows the loaded model, its memory, whether it is generating, and the runner's own CPU, memory and GPU time. Tokens/sec appears only when a runner actually reports it, and system GPU is never attributed to a model.
- **Processes:** a native table with filters, search, high-usage highlighting, AI-process marking and an inspector.
- **Memory, Compute, Disk & Network and History** screens, with a 60 s, 5 min or 30 min window.
- **Menu bar:** a live summary plus a popover with the machine's health, CPU, GPU and memory, and the active model.
- **Honest numbers:** every value has a quality class (exact, reported, calculated, estimated or unavailable) and a scope (whole Mac, runner process or model), shown when you hover it.
- **Lightweight:** one sampling loop that slows down when nothing is on screen; under 1% CPU while it sits in the menu bar.
- **Private:** no telemetry, accounts or uploads. The only network requests go to AI runners on 127.0.0.1.
- Opens at login if you want it to, starting quietly in the menu bar.
