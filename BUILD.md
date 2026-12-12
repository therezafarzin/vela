# Building
Requirements: macOS 13+, Xcode 15+ (Swift 5.9+) or the Command Line Tools, Python 3 (for the string generator).

```bash
swift build                 # debug build
swift run MacThermalMonitor # run from the terminal (Bundle.module finds localizations)
scripts/test.sh             # unit tests
SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" scripts/build_app.sh
scripts/install.sh
```
`security find-identity -v -p codesigning` lists signing identities. Without one the bundle is ad-hoc signed ("-"): fine for local use, but Gatekeeper treats downloaded copies as unsigned. Never disable Gatekeeper/SIP.
Open in Xcode: `open Package.swift` (File ▸ Open the folder). Run the `MacThermalMonitor` scheme.
Localization: edit `scripts/fa_translations.py`, then `python3 scripts/gen_strings.py` (also enforced by `build_app.sh` and a unit test).
