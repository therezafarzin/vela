Vela 5.1.2 • macOS 13+
Build from the project directory with Xcode 27:
swift test
swift build -c release --arch arm64 --arch x86_64
bash scripts/package-local.sh
Output: ../Vela.app. Local ad hoc signing. The legacy build and install scripts are obsolete.
Vela uses com.macthermalmonitor.vela to coexist with version 4. Settings are independent.
Cleanup uses one NSWorkspace recycle request. macOS controls prompts and may refuse access.
Tests use fixtures. Administrator approval, real removals and Intel runtime require separate validation.
