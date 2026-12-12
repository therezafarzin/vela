# Architecture
```
Sources/
  MTMCore/            (no UI; unit-tested)
    Support/          Reading<T>, Fmt (locale/Persian digits), HistoryStore (1 h fine + 24 h coarse), AppIdentityResolver
    Metrics/          CPU/Memory (Mach), Battery/GPU/DiskIO (IORegistry), Sensors (HID+SMC), MetricsCollector (actor), Diagnosis
    Network/          NetworkMonitor (getifaddrs, wrap-safe), NetworkInfoProvider (SC, CoreWLAN), PublicIPService, ProcessNetwork (nettop parser/stream, aggregation)
    Processes/        ProcessSampler (sysctl+libproc, ps fallback), ProcessGuard/Controller, ConnectionMonitor (libproc sockets), PortKnowledge
    Storage/          StorageModels (+rules, RemovalPolicy), StorageScanner (POSIX walk, cancellable), StorageCache, DiskSize
    Leftovers/        Models, InstalledAppIndex, KnownAppsStore, LeftoverScanner, BatchRemover (+history, AdminShell)
    Startup/          launchd job inventory
  MacThermalMonitor/  (SwiftUI)
    State/            AppSettings, MonitorHub (adaptive loop, visibility/sleep/path handling, alerts), StorageModel, LeftoverModel
    Views/            one file per sidebar section + Components, MenuBarView
    Localization.swift  L("English key") → Resources/{en,fa}.lproj
```
**MVVM + DI:** views read `MonitorHub`/`StorageModel`/`LeftoverModel` (environment objects). Core services are plain types injected through initialisers (`LeftoverEnvironment`, `StorageRules`, `Trashing`, admin runner closure), which is what makes tests use temp fixtures only.
**Concurrency:** stateful samplers live in actors (`MetricsCollector`, `ProcessCollector`); scans run on utility GCD queues bridged to async with `withTaskCancellationHandler`; nettop is one child process with a debounced reader.
**Adaptive work:** the hub loop samples at the user interval when the window is visible, ≥5 s when only the menu bar needs data, 15 s otherwise; processes/connections/nettop run only for the visible section; duplicate loops are impossible (`loop` guard); sleep stops everything and wake resets baselines; `NWPathMonitor` resets network baselines.
**Storage accounting:** every file is assigned to exactly one category by the deepest matching path rule (subtrees of other categories are excluded from the parent). Archive extensions override Documents/Downloads/Desktop/Other. Hard links dedupe by (dev, ino); symlinks never followed; sizes are `st_blocks*512`. `unattributed = used − Σmeasured` (never negative; `overcount` reported otherwise). Dirs <256 KB are pruned from the tree; files ≥1 MB listed individually; max 300 children per directory (remainder in `hiddenBytes`).
**Direction heuristic:** listening if LISTEN/unconnected UDP; incoming if the local port is a known listener; outgoing if local ≥49152 and remote <49152; otherwise unknown.
**Leftover confidence:** high = previously seen installed (KnownApps) or orphaned launch item; medium = ID-shaped match with no installed/running/LaunchServices app; low = vendor shared or name-only → review-only (not selectable). Installed ids include nested helpers/XPC/plug-ins.
