# Vela 6.0.0

Native macOS system monitor (Swift 5.9 / SwiftUI, macOS 13+, Apple Silicon + Intel). English and Persian (RTL).

Sections: **Dashboard · Processes · Network · Ports · Leftovers · Storage · Hardware · Startup · Settings**, plus a configurable menu bar monitor.

| Area | What it does |
|---|---|
| Network | Real-time down/up (physical interfaces only, VPN excluded), history 1 min–1 day, local/public IP (public lookup opt-in), Wi-Fi/Ethernet/VPN info, per-application traffic grouped by parent app (via `nettop`) |
| Ports | Listening / active / incoming / outgoing / localhost / external views, direction "unknown" state, port inspector (owner, why open, reachability, essential?, consequences), safe quit with identity revalidation |
| Leftovers | Evidence-based detection (bundle IDs, install records, orphaned launch items), confidence levels, review-only items, **one batch / one confirmation / ≤1 admin prompt**, Trash + undo, dry run, exclusions, history, uninstall mode |
| Storage | 16 categories + unattributed, treemap, full drill-down with breadcrumbs, large files, Quick Look, Trash, honest System / System Data / Other, cancellable background scan, cached result |
| Hardware | CPU per core, GPU, temperatures (all sensors), fans, battery (cycles, health, power), disk I/O, memory, thermal pressure |
| Dashboard / Menu bar / Alerts | Diagnosis from real measurements, selectable menu-bar metrics, threshold notifications |

Nothing is invented: unavailable readings show a reason instead of a number.

## Quick start
```bash
swift test
bash scripts/package-local.sh
```

See [Architecture](ARCHITECTURE.md) and [Security](SECURITY.md).

## Dependencies
No third-party packages. System frameworks only: SwiftUI, Charts, AppKit, IOKit, SystemConfiguration, CoreWLAN, Network, UserNotifications, QuickLookUI (via SwiftUI). System tools: `nettop`, `ps` (fallback), `tmutil` (snapshot list), `osascript` (one admin prompt).

## Known limitations
per-component power (CPU/GPU/ANE W) needs privileged `powermetrics`/IOReport and is not shown; Apple Silicon temperatures use an undocumented interface; per-process data for other users' processes is limited without privileges; Storage numbers cannot exactly match System Settings; Login Items (Background Items) cannot be enumerated with public APIs.
