# OfficePeek review — presentation UI, app/window lifecycle, tests, CI/build, docs

- **Reviewer:** reviewer-presentation (task-3)
- **Repo:** `/Users/donglua/proj/opensource/OfficePeek` — branch `main`, HEAD `8fd8ae2` (`v0.11.1`, 2026-12-30)
- **Mode:** READ-ONLY static review (no repository file changed). One shared full test run was read from `/tmp/officepeek-review/tests.log` (15:41): **54 tests / 9 suites, EXIT:0, reported test time 0.319 s**. Additional probes: `UTType` validation via `swift /tmp/uti_check.swift`, `lipo`/`file` on the existing `.build/release` binary, git tag/plist/workflow inspection.
- **Scope:** `Sources/OfficePeek/Presentation/*.swift`, `Sources/OfficePeek/App/OfficePeekApp.swift`, `Tests/OfficePeekTests/*.swift`, `scripts/build-app.sh`, `.github/workflows/*.yml`, `Resources/Info.plist`, `docs/superpowers/**`, `README.md`, `RELEASE_NOTES.md`. Out of scope (other reviewers): `AppState.swift`/recent-store core, `OfficePeekKit` deep logic, `Views/*` deep review. I only report cross-cutting issues from those files (menu wiring, release, docs).
- **Severity scale:** P0 = ship-blocker/data loss; P1 = high (core feature broken in a common path / release integrity); P2 = medium (real defect or process risk, limited path); P3 = low / polish / hardening.
- **Confidence:** high = directly evidenced in code or command; medium = code evidence + well-known AppKit/SwiftUI/GitHub behavior, not executed here; low = needs manual reproduction (explicitly marked “needs repro”).

## Top findings at a glance

1. **PRES-1 (P2)** Held navigation keys are not repeat-filtered → holding space/arrow/Return skips many slides. `PresentationWindowController.swift:165-171,198-207`.
2. **PRES-2 (P2)** Release workflow names the asset from the tag but never puts the version into `Info.plist`; stale `workflow_dispatch` default `0.9.0` can `--clobber` an old release. `release.yml:32-53,83-103`, `Info.plist:21-24`.
3. **PRES-3 (P2)** Release workflow is triggered twice per release (`push tags` + `release: released`) and the tag-push run itself publishes a release → second full build / clobber. `release.yml:3-9,96-107`.
4. **PRES-4 (P2)** Shipped app is single-arch (verified: `.build/release/OfficePeek` is arm64-only) although CI installs both Rust targets and builds a universal xcframework; README says “macOS 14+” with no arch caveat. `build-app.sh:44`, `ci.yml:41`, `release.yml:71`, `README.md:40,54`.
5. **PRES-5 (P2)** `codesign` errors are swallowed (`|| true >/dev/null 2>&1`) and no signature verification happens before upload, while release notes advertise ad-hoc signing. `build-app.sh:60-62`, `RELEASE_NOTES.md:10`.
6. **PRES-6 (P2, needs repro)** Starting presentation while the reader window is fullscreen skips presentation-options handling and the presentation window is not allowed into the fullscreen space. `PresentationWindowController.swift:112,134-143`.
7. **PRES-7 (P2, needs repro)** After the last window is closed, opening a document from Finder only mutates `AppState`; no code makes sure a window exists. `OfficePeekApp.swift:18-21,41-45,48-73`.
8. **PRES-8 (P2, needs repro)** ⌘W is reassigned to “返回欢迎主页”, colliding with the standard Close Window shortcut; on Welcome the window cannot be closed by keyboard. `OfficePeekApp.swift:55-59`.
9. **PRES-9 (P3)** `CommandMenu("视图")` duplicates SwiftUI’s built-in View menu; `TextEditingCommands()` likely adds ⌘F/⌘G Find shortcuts that collide with the app’s custom ones. `OfficePeekApp.swift:85-123,139-159`.
10. **PRES-10..18 (P3)** CLI arg scan too broad; no termination cleanup; HUD not re-shown after unblanking; timer tests are wall-clock sleeps; `ThemeTests` is tautological; missing window/controller tests (spec-claimed last-slide sync not asserted); `docs/` is git-ignored and stale; CI supply-chain hygiene; stale xcframework reuse. Details below.

## Prioritized finding table

| ID | Sev | Conf | Finding | Primary location |
|----|-----|------|---------|------------------|
| PRES-1 | P2 | high | Held key repeats are handled as navigation → multiple slides skipped | `Sources/OfficePeek/Presentation/PresentationWindowController.swift:165-171,198-207` |
| PRES-2 | P2 | high | Release version not derived/validated against `Info.plist`; stale dispatch default can clobber v0.9.0 | `.github/workflows/release.yml:12-14,32-53,83-103`; `Resources/Info.plist:21-24` |
| PRES-3 | P2 | high | Release workflow double-triggers (tag push + release released); tag push auto-publishes release | `.github/workflows/release.yml:3-9,20-22,96-107` |
| PRES-4 | P2 | high | Release app is single-arch; docs claim macOS 14+ with no arch caveat | `scripts/build-app.sh:44`; `.github/workflows/ci.yml:41`; `.github/workflows/release.yml:71`; `README.md:40,54` |
| PRES-5 | P2 | high | codesign failure silently ignored, no verification before packaging/upload | `scripts/build-app.sh:60-62`; `RELEASE_NOTES.md:10` |
| PRES-6 | P2 | medium (needs repro) | Start presentation from fullscreen reader: presentation options skipped, window excluded from fullscreen space | `PresentationWindowController.swift:112,134-143` |
| PRES-7 | P2 | medium-low (needs repro) | Open-from-Finder after closing the last window leaves no visible window | `OfficePeekApp.swift:18-21,41-45` |
| PRES-8 | P2 | medium (needs repro) | ⌘W reused for “返回欢迎主页”, overloads standard Close Window; no keyboard close on Welcome | `OfficePeekApp.swift:55-59` |
| PRES-9 | P3 | medium-low | Duplicate View menu; `TextEditingCommands()` vs custom Find shortcuts | `OfficePeekApp.swift:85-123,139-159` |
| PRES-10 | P3 | high | CLI arg scanning treats any existing non-dash argument as a document path | `OfficePeekApp.swift:8-15` |
| PRES-11 | P3 | low | No terminate cleanup when quitting during presentation | `OfficePeekApp.swift:5-34`; `PresentationWindowController.swift:260-279` |
| PRES-12 | P3 | high | After unblanking with B/W or navigation key, HUD is never re-scheduled | `PresentationViewModel.swift:57-76,118-136` |
| PRES-13 | P3 | high | Timer tests use wall-clock sleeps (3× margin); sleep-based cache-invalidation test | `Tests/OfficePeekTests/PresentationAppTests.swift:104-129`; `OfficePeekTests.swift:584` |
| PRES-14 | P3 | high | `ThemeTests` is tautological (mirrors literals, `_ =` no-ops); no behavior coverage | `Tests/OfficePeekTests/ThemeTests.swift:9-66` |
| PRES-15 | P3 | high | Missing presentation controller/window tests; spec-claimed last-slide sync not asserted | `PresentationAppTests.swift:205-224`; `docs/...presentation-mode-design.md:110` |
| PRES-16 | P3 | high | `docs/` is gitignored/untracked + stale; README claims; WelcomeView hardcoded “v0.9.0” (lead-confirmed) | `.gitignore:9`; `README.md:23`; `WelcomeView.swift:60`; spec/plan paths |
| PRES-17 | P3 | high | CI supply chain: mutable third-party ref, persisted credentials in write-token release job, no timeouts | `.github/workflows/release.yml:28-29,55-65,73-77` |
| PRES-18 | P3 | high | `build-app.sh` SDK fallbacks disagree with `Package.swift` (lead-confirmed); stale xcframework silently reused | `scripts/build-app.sh:14-23,27-31` |

---

## Detailed findings

### PRES-1 — Held navigation keys repeat through slides (no `isARepeat` guard)

- **Severity / confidence:** P2 / high (code is unambiguous).
- **Location:** `Sources/OfficePeek/Presentation/PresentationWindowController.swift:33-38` (event payload has no repeat flag), `:165-171` (keyDown extraction), `:198-207` (consume → `viewModel.handle(command)`), `PresentationKeyMap` in `Sources/OfficePeekKit/Presentation/PresentationInput.swift:44-77`.
- **Trigger:** Hold `→`, `↓`, `Space`, `PageDown`, `PageUp`, `N`/`P`, or `Return`/keypad Enter for ~1 s during playback. AppKit emits repeated `keyDown` events with `NSEvent.isARepeat == true` (typical repeat rate 10–30 Hz after a short delay).
- **Evidence:** The monitor listens to `.keyDown` and re‑encodes only `windowID/keyCode/charactersIgnoringModifiers/modifierFlags`; `consume(.keyDown)` unconditionally maps and calls `viewModel.handle(command)` for every event. `PresentationSession.apply(.next)` increments `currentSlide` with no repeat suppression. `Return` is `.commitJump`: the first repeat commits the jump, subsequent repeats have an empty buffer and each become `.next`. Every advance also calls `renderer.show(slide:)`, cancelling/creating render tasks.
- **Impact:** Common presentation gesture (holding space/arrow to move on) can skip 10–30 slides and flood the renderer. Not covered by tests (fixtures always send single commands).
- **Suggested fix:** include `event.isARepeat` in `MonitoredPresentationEvent.keyDown`; in `consume`, return `true` (consume, do not act) for repeats of navigation/commit keys (digit repeats could also be dropped). Alternative: add `isRepeat: Bool = false` to `PresentationKeyMap.command` and return `nil` (then consume anyway to avoid system beep). Add a regression test at the event-router level.

### PRES-2 — Release version is never written/validated against `Info.plist`; stale dispatch default can overwrite an old release

- **Severity / confidence:** P2 / high.
- **Location:** `.github/workflows/release.yml:12-14` (default `0.9.0`), `:32-53` (version resolution), `:83-88` (asset naming), `:96-104` (`gh release upload --clobber`), `Resources/Info.plist:21-24` (`0.11.1` / `12`), `scripts/build-app.sh:50` (copies plist verbatim).
- **Trigger / scenarios:**
  1. Tag `v0.12.0` (or a future dispatch) without a manual plist bump → workflow produces `OfficePeek-0.12.0-macOS.zip` whose app reports `CFBundleShortVersionString = 0.11.1`, `CFBundleVersion = 12` (About box, CrashReporter, any future update check).
  2. Running `workflow_dispatch` without changing the prefilled input `0.9.0` on current `main`: `v0.9.0` exists, so `gh release view v0.9.0` succeeds and `gh release upload --clobber` replaces the historical 0.9.0 assets with a current build; or, if absent, `gh release create v0.9.0` creates it at default-branch HEAD.
- **Evidence:** `VERSION` only feeds `ASSET_NAME`; no `plutil`/`PlistBuddy` step and no comparison with `Resources/Info.plist`. `build-app.sh` copies `Resources/Info.plist` unchanged. Current tag/plist happen to agree (`v0.11.1`, `0.11.1`, `12`) so this is a latent release-process defect, not a current mismatch.
- **Suggested fix:** pass `OFFICEPEEK_VERSION` into `build-app.sh` and apply it to the copied plist (`plutil -replace CFBundleShortVersionString`; derive `CFBundleVersion` monotonically); fail the job if tag != plist version; add `--verify-tag`; remove the default from `workflow_dispatch` (or require a typed confirmation) and never `--clobber` a published tag without an explicit override; add a cheap CI lint (`test "$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)" = "${TAG#v}"`).

### PRES-3 — Release workflow double-triggers (tag push and `release: released`)

- **Severity / confidence:** P2 / high for duplicate run; GitHub event semantics need no exotic assumptions.
- **Location:** `.github/workflows/release.yml:3-9` (both triggers), `:20-22` (same concurrency group, `cancel-in-progress: false` → queued not deduped), `:96-107` (tag-push path calls `gh release create` when no release exists), `:73-77` (the full build incl. Rust + tests).
- **Trigger:** Push tag `v0.11.1`. Run A starts from `push: tags`; it builds and (no release exists) calls `gh release create`, publishing it. Publishing emits `release: released`, launching Run B for the same ref. Same concurrency group means B runs *after* A (not cancelled), rebuilding everything again and re-uploading via `--clobber`. Additionally a normal user flow “create release in GitHub UI for an existing tag” also yields tag push run + release run. Under different `github.ref` shapes (dispatch vs tag) the runs are not serialized at all.
- **Impact:** doubles an expensive macOS+universal-Rust build and test run for every release; tag push unexpectedly publishes a release, breaking a draft-based release flow and making the `release` trigger largely redundant. `--clobber` hides the duplicate.
- **Suggested fix:** keep exactly one trigger: either `push: tags` only (then remove `release`) or `release: published` only (create the release first). If both are kept, gate the job (`if: github.event_name == 'push' && ...` / conditionally skip create when invoked from release) or give them different jobs; add `concurrency` dedupe. Consider `gh release create --draft` in the tag path.

### PRES-4 — Release artifact is single-architecture; docs claim macOS 14+ with no arch caveat

- **Severity / confidence:** P2 / high (direct evidence on the local build; runner mapping is the only assumption).
- **Location:** `scripts/build-app.sh:44` (`swift build -c release`), `:49` (copies single `.build/release/OfficePeek`); `.github/workflows/ci.yml:41` and `.github/workflows/release.yml:71` (install both `aarch64-apple-darwin` + `x86_64-apple-darwin`); `README.md:40,54`; `Resources/Info.plist:25-26` (`LSMinimumSystemVersion 14.0`).
- **Evidence:** `file .build/release/OfficePeek` → `Mach-O 64-bit executable arm64`; `lipo -archs` → `arm64`. The linked `CJZOffice.xcframework` locally is universal (`lipo` → `x86_64 arm64`, built with `CI=true` so `build-macos.sh` sets `UNIVERSAL=1`), and both Rust targets are installed in CI. `swift build -c release` builds only the host arch: on GitHub’s current arm64 `macos-latest` the shipped zip is arm64-only. No doc mentions Apple Silicon requirement.
- **Trigger:** Intel Mac user on macOS 14/15 downloads `OfficePeek-0.11.1-macOS.zip` → “Bad CPU type in executable”. (Same applies in reverse if the runner is x86_64.) Wasted universal-xcframework build/link step either way.
- **Suggested fix:** build both slices and lipo: `swift build -c release --arch arm64 --arch x86_64` (note the binary path becomes `.build/apple/Products/Release/OfficePeek` or query `swift build --show-bin-path`), then assert `lipo -archs` contains both; or explicitly scope/announce arm64-only and drop the unused x86_64 Rust target. Add an arch assertion in `build-app.sh`/CI.

### PRES-5 — `codesign` failures are swallowed; nothing verifies the signature before upload

- **Severity / confidence:** P2 / high.
- **Location:** `scripts/build-app.sh:60-62`:
  ```bash
  if command -v codesign >/dev/null 2>&1; then
      codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true
  fi
  ```
  `.github/workflows/release.yml:73-77` (just calls the script), `RELEASE_NOTES.md:10` (“本包为 ad-hoc 签名、未公证”).
- **Trigger:** codesign fails (malformed bundle, xattr issue, locked file, missing binary, etc.) → script continues and zips an unsigned/invalid bundle; the release workflow uploads it. Users then see Gatekeeper “app is damaged” and `xattr -cr` cannot fix a missing signature. `--deep` is explicitly discouraged by Apple for signing (signs nested code incorrectly, hides which nested item failed); a single-executable app does not need it.
- **Evidence:** `|| true` + suppressed output means the only diagnostic is absent; there is no `codesign --verify`, `spctl --assess` or `lipo` check anywhere in the script or workflow.
- **Suggested fix:** drop `--deep`; let `codesign` fail the script (and print its output; the CI trap will annotate it); then run `codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"` and fail on nonzero; optionally log `codesign -dv --verbose=4` and `spctl --assess --type execute` (expected rejection without notarization, but should be a recorded known state); consider Developer ID + notarization later.

### PRES-6 — Starting presentation from a fullscreen reader window (needs repro)

- **Severity / confidence:** P2 / medium — code path evident, exact AppKit Space outcome needs a real repro.
- **Location:** `Sources/OfficePeek/Presentation/PresentationWindowController.swift:104-117` (`styleMask: [.borderless]`, `collectionBehavior = [.fullScreenNone]`), `:134-143`:
  ```swift
  let currentOptions = NSApp.presentationOptions
  if !currentOptions.contains(.fullScreen) {
      previousPresentationOptions = currentOptions
      NSApp.presentationOptions = [.hideDock, .hideMenuBar]
  }
  ```
- **Trigger:** Put the reader window into native fullscreen (green button / ⌃⌘F), then press ⌘↩ / ⌘⇧↩ or the toolbar Play button.
- **Reasoning:** While a window is fullscreen, `NSApp.presentationOptions` includes `.fullScreen`, so `show()` skips setting `[.hideDock, .hideMenuBar]` and skips saving previous options. The new borderless window has `collectionBehavior = [.fullScreenNone]` only — no `.fullScreenAuxiliary` — so it cannot join the reader’s fullscreen Space; `makeKeyAndOrderFront` either moves the user to another Space (with normal menu bar/Dock chrome) or leaves it behind the fullscreen window. Either way F2 (“cover target screen, hide Dock/menu bar”) is not met.
- **Suggested fix:** before starting, if the reader window is fullscreen, either exit its fullscreen (wait for the transition) or give the presentation window `.fullScreenAuxiliary` + appropriate level and don’t gate presentation-options setup on `.fullScreen` (set options after activation). Add fullscreen-start to the manual checklist.
- **Evidence gap:** manual checklist in the plan is unchecked (`docs/superpowers/plans/2026-11-24-presentation-mode.md:2012-2028`), so no recorded validation for this path.

### PRES-7 — Opening a document from Finder after closing the last window (needs repro)

- **Severity / confidence:** P2 / medium-low.
- **Location:** `Sources/OfficePeek/App/OfficePeekApp.swift:18-21` (`application(_:open:)` calls only `AppState.shared.openDocument(at:)`), `:41-45` (`WindowGroup`), `:48-73` (`.newItem` group replaced so no “New Window”); no `applicationShouldHandleReopen`, no `openWindow`/`NSApp.windows` show, no `applicationShouldTerminateAfterLastWindowClosed`.
- **Trigger:** Close the main window with the red button (app keeps running because no last-window-terminate policy), then double-click a `.docx` in Finder / `open file.docx` while the app is running.
- **Reasoning:** the delegate updates `AppState.activeFileURL`, but if the `WindowGroup` has no window, nothing orders one front. If SwiftUI’s default reopen handling doesn’t cover `open` AppleEvents (it covers Dock reopen, not necessarily odoc), the app activates with no window; clicking the Dock icon may then reveal it. Closing the window entirely and reopening documents is a normal macOS workflow.
- **Suggested fix:** implement `applicationShouldHandleReopen(_:hasVisibleWindows:)` (show existing window or open a new one) and make `application(_:open:)` ensure a window exists before/after setting state (e.g. `NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)` or `openWindow(id:)` via a coordinator); decide last-window-close policy; add a manual test.
- **Also related:** multiple URLs in `application(_:open:)` are silently discarded (`urls.first` only, line 19).

### PRES-8 — ⌘W reassigned to “返回欢迎主页” collides with the standard Close Window shortcut (needs repro)

- **Severity / confidence:** P2 / medium.
- **Location:** `OfficePeekApp.swift:48-59`:
  ```swift
  CommandGroup(replacing: .newItem) {
      Button("打开文档…") { … }.keyboardShortcut("o", modifiers: [.command])
      Button("返回欢迎主页") { appState.closeDocument() }
          .keyboardShortcut("w", modifiers: [.command])
          .disabled(appState.activeFileURL == nil)
  ```
- **Reasoning:** SwiftUI `WindowGroup` apps have a default File → “Close Window” ⌘W (`.newItem` replaces New/New Window, but Close remains). Now two enabled menu items share ⌘W while a document is open; resolution depends on menu order/OS and one of the two semantics silently wins. When on Welcome (`activeFileURL == nil`) the custom item is disabled; with no default close available after replacing the group, there may be **no keyboard way to close the window** (and ⌘Q quits the whole app). If default Close still exists it closes the window, but that conflicts with the advertised “返回欢迎主页” behavior depending on state.
- **Suggested fix:** give “返回欢迎主页” a non-standard shortcut (e.g. ⌘⇧W or none) and leave “Close Window” on ⌘W; or replace the close command explicitly. Verify the actual menu bar via Accessibility/AppleScript after a build.

### PRES-9 — Duplicate “视图” menu and likely Find-shortcut collisions with `TextEditingCommands()`

- **Severity / confidence:** P3 / medium-low.
- **Location:** `OfficePeekApp.swift:85-123` (custom `CommandMenu("查找与导航")`, ⌘F/⌘G/⌘⇧G), `:139-157` (`CommandMenu("视图")`), `:159` (`TextEditingCommands()`).
- **Reasoning:** SwiftUI’s default `WindowGroup` menu bar already contains a View menu (localized “显示” on Chinese macOS / “View” in English) with Show Toolbar / Enter Full Screen. Adding another top-level `CommandMenu("视图")` produces two view-like menus. `TextEditingCommands()` adds the built-in Edit → Find commands (⌘F Find, ⌘G Find Next, ⌘⇧G Find Previous); these can be enabled when a text field (e.g. the app’s own search field) is focused, and then compete with the custom 查找与导航 items for the same key equivalents — shortcut resolution picks the first enabled item, which may be the built-in one, so `appState.findNext()` never runs. (The exact SwiftUI default menu content must be verified by menu inspection; labeled medium-low.)
- **Suggested fix:** append into the existing View menu via `CommandGroup(after: .toolbar)` instead of a new `CommandMenu("视图")`, or remove the custom one; drop `TextEditingCommands()` (or replace `.textEditing` with only Undo/Redo/Cut/Copy/Paste) if its Find commands are not wanted; after building, script the menu bar to check for duplicate key equivalents.
- Note also `Button("关闭查找栏")… .keyboardShortcut(.escape, modifiers: [])` (`:104-108`): a bare Esc key equivalent in the menu is unusual and relies on menu resolution; the presentation local monitor documents that it must shadow it. It is disabled when no search is presented so it should not swallow Esc in that state — verify.

### PRES-10 — CLI argument scan treats any existing non-dash argument as a document path

- **Severity / confidence:** P3 / high.
- **Location:** `OfficePeekApp.swift:8-15`.
- **Trigger:** Launch via Xcode/`open --args` with arguments whose value does not start with `-`, e.g. `-NSDocumentRevisionsDebugMode YES` when a file/dir `YES` exists in the cwd (relative path is resolved against cwd), or `-SomeFlag ./notes.docx`. Any such value gets opened with no extension/validity filter.
- **Suggested fix:** accept only arguments that look like document paths: absolute/`file://` URLs ending in one of `DocumentRouter.supportedExtensions`, or at least skip known `-NS*` option values; document the supported CLI form. Also de-dupe against the `application(_:open:)` URL (if both arrive, currently the last call wins).

### PRES-11 — No app-termination cleanup when quitting during presentation (low confidence on user-visible impact)

- **Severity / confidence:** P3 / low (needs repro; speculative on cursor state persisting).
- **Location:** `OfficePeekApp.swift:5-34` has no `applicationWillTerminate`; `PresentationWindowController.tearDown()` (`:260-279`) is the only place that restores `NSApp.presentationOptions`, removes the event monitor, cancels renderer tasks and calls `cursor.unhide()`.
- **Trigger:** ⌘Q while presenting (allowed: `PresentationKeyMap` passes command-modified keys through; plan checklist includes “播放中 ⌘Q 正常退出”).
- **Reasoning:** AppKit termination usually does not send `windowWillClose` to the window delegate; so the controller’s cleanup path may never run. The OS reclaims app-scoped presentation options/monitors at process exit, but an unmatched `NSCursor.hide()` (laser mode) may leave the system pointer hidden; the HUD task is cancelled only via `viewModel.finish()`.
- **Suggested fix:** in the delegate add `applicationWillTerminate { AppState.shared.endPresentation() }` (and/or observe `NSApplication.willTerminateNotification` in the controller → `dismiss()`); test with laser active then ⌘Q.
- **Related observation:** `NSApp.presentationOptions` is restored before `orderOut/close` in `tearDown` (`:272-278`) — a brief menu-bar/Dock flash behind the still-visible window; reorder to hide window first, then restore options.

### PRES-12 — HUD never re-appears after unblanking with B/W or a navigation key

- **Severity / confidence:** P3 / high (straight-line code).
- **Location:** `PresentationViewModel.swift:57-76` (`handle`), `:118-136` (`revealHUD`/`hideHUD`), `PresentationView.swift:18` (`if isHUDVisible && blankMode == .none`).
- **Trigger:** Press `B` (HUD hides, pending 2.5 s task cancelled), then press `B` again (or `→`) to restore the slide. `session.apply` only clears `blankMode` and returns (no slide change); `handle` sees `slideChanged == false`, `command != .toggleLaser`, `blankMode == .none` → does not call `revealHUD()`; no timer is alive, so the HUD stays hidden until the pointer moves or a later slide change. Same after W/black→restore.
- **Suggested fix:** capture `previousBlank = session.blankMode`; when it changes to `.none`, call `revealHUD()`; add a ViewModel test (`toggleBlack` twice → `isHUDVisible`). Also `pointerMoved` in blank mode currently sets `laserPoint` (hidden by view) and the stale point pops back after unblanking.

### PRES-13 — Timer tests are wall-clock sleep races

- **Severity / confidence:** P3 / high.
- **Location:** `Tests/OfficePeekTests/PresentationAppTests.swift:104-115` (30 ms delay, sleeps 200 ms), `:117-129` (40 ms delay, sleeps 120 ms), `Tests/OfficePeekTests/OfficePeekTests.swift:584` (`Task.sleep(20 ms)` to force a new mtime for disk-cache invalidation).
- **Evidence / risk:** `hudAutoHides` asserts `!vm.isHUDVisible` after 200 ms for a 30 ms Task; `toggleLaserRevealsHUD` after 120 ms for a 40 ms Task (only 3× margin). Under a loaded CI runner or if the MainActor is busy, the sleep continuation can run late and the assertion fails (false negative). The shared run shows these at 0.31 s / 0.27 s; suite total 0.319 s. `Task.sleep` for file mtime can still race on unusual filesystems/clock granularity.
- **Suggested fix:** inject a test clock/scheduler into `PresentationViewModel` (e.g. `Clock` or `sleep` closure) and use `TestClock`-style manual advance, or poll with a deadline helper (`withTimeout`/`eventually`) instead of fixed sleeps; for cache invalidation set an explicit older mtime with `FileManager.setAttributes` instead of sleeping. Also assert that the timer hides *again* after toggling.

### PRES-14 — `ThemeTests` is tautological and does not test behavior

- **Severity / confidence:** P3 / high.
- **Location:** `Tests/OfficePeekTests/ThemeTests.swift:9-35` (compares `ThemeColor.docxPrimary` to a duplicate literal), `:37-49` (`_ = ThemeTypography.…` statements — no assertion, can never fail), `:51-66` (duplicates spacing/radius numbers).
- **Evidence:** only real mapping assertions are `color(for:)`/`tint(for:)`; those are trivial identity switches. A token edit requires editing the test mirror; no layout/contrast/semantic behavior is covered, while 3 of 54 tests are spent on this. The `_ =` lines are pure no-ops that would survive deletion of the tokens’ use everywhere.
- **Suggested fix:** delete the literal mirror tests; replace with a small number of meaningful checks (format → badge label/color mapping, `badgeLabel(for:fileURL:)` CSV/TSV override — currently only exercised incidentally in `OfficePeekTests`), or a snapshot/accessibility test; at minimum drop the `_ =` blocks.

### PRES-15 — Missing critical presentation window/controller tests; spec’s promised last-slide assertion is absent

- **Severity / confidence:** P3 / high.
- **Location:** `Tests/OfficePeekTests/PresentationAppTests.swift:205-224`, `:44-49`; spec `docs/superpowers/specs/2026-11-24-presentation-mode-design.md:104-110`; plan Task 7 manual checklist lines 2012-2028.
- **Gaps (concrete):**
  1. **No tests at all for `PresentationWindowController`**: window flags (borderless/canBecomeKey/full-screen frame), `presentationOptions` save/restore, event-monitor installation/filtering/removal, `didChangeScreenParametersNotification` handling, `windowWillClose` path, `isTornDown` re-entrancy, screen-removal exit. The one testable seam is `presenterFactory` — the fake bypasses the real controller entirely (acknowledged in spec §2.2 to avoid real windows, but no substitute exists).
  2. **Spec-claimed last-slide sync is not asserted.** Spec line 110 says to test `endPresentation(lastSlide:) 同步 currentPage`. `startsAndEndsPresentation` calls `onExit(2)` then only checks `!isPresenting` and `dismissCount` (lines 217-224); `endPresentation(lastSlide: 3)` has no assertion on `previewController.currentPage`. So F8 (“退出后阅读视图同步演示最后停留的页”) is effectively unverified.
  3. **`.currentSlide` start is not meaningfully tested**: the test calls `startPresentation(.currentSlide)` while `previewController.currentPage == 1` and asserts `request.startSlide == 1` (lines 205-211) — indistinguishable from `.beginning`. No test for currentPage > 1, no test for `.beginning` when currentPage > 1, no screen argument test, no `resolvePresentationSlideCount()` fallback (metadata nil) test.
  4. **No test for the event layer**: key repeat (PRES-1), non-target-window event pass-through, ⌘-key pass-through at the monitor, right-click → previous, scroll accumulation through `consume` (only the accumulator is unit-tested), or target-window identity.
  5. **No view/menu test**: PresentationView states (loading/placeholder/failed/loadError), HUD button enablement, menu disabled-state matrix; no Info.plist ↔ `DocumentRouter.allowedContentTypes` consistency test (only `#expect(!allowedContentTypes.isEmpty)` at `DocumentRoutingTests.swift:61`).
- **Suggested fix:** extract seams from the controller: `PresentationScreenProviding` (screen list/frame/device number), `PresentationSystemUI` (presentation options + activation), a pure `PresentationEventRouter` (takes `MonitoredPresentationEvent`-like values + target window ID → command), and inject `NSScreen` substitutes. Add tests for lastSlide sync, start page > 1, and event routing incl. repeat. Add an `Info.plist`/router consistency script to CI and a menu-enablement test or checklist.
- **Test-suite positives:** 54 tests pass in ~0.32 s (shared log); fixtures are deterministic (fixed DOS timestamps, STORE zip, no network), temp dirs use UUID + cleanup; `@MainActor` used correctly; pure state machine/keymap/scroll tests are good and fast. The many integration tests mostly assert JZOfficeKit rendering details (element fills, merges, footnote text) — they protect dependency upgrades but are brittle across JZOfficeKit visual changes and couple the app test target to SDK internals; keep but consider moving to SDK-side tests / marking them as an integration suite.

### PRES-16 — `docs/` is git-ignored/untracked and stale; version/doc drift

- **Severity / confidence:** P3 / high.
- **Evidence:**
  - `.gitignore:9` contains `docs/`; `git ls-files docs` returns 0 files and `git check-ignore -v docs/superpowers/specs/2026-11-24-presentation-mode-design.md` matches. All six spec/plan files exist only in this working copy; none of the plan “Commit” steps could have committed them. They cannot be reviewed from git history or seen by clones/CI.
  - Stale docs: spec line 4 and plan lines 9/15 say the dependency is `../JZOfficeAndroid/viewer-macos`; README:54 and `Package.swift:29` now require `../JZOfficeKit/viewer-macos` (renamed by commit 7b851a3 / doc commit f701439). Spec line 104 refers to `Tests/OfficePeekTests/PresentationTests.swift`, which does not exist (actual `PresentationKitTests.swift` + `PresentationAppTests.swift`). Spec §2.2 says `previousPresentationOptions` is always saved; code now skips when `.fullScreen` (line 136). All plan checkboxes are unchecked (25 + 19 + 49 `[ ]`, 0 `[x]`), so the “manual acceptance” checklist at plan lines 2012-2028 has no recorded result.
  - `README.md:23` says “双击 Finder 文件关联打开”; `Info.plist` declares every type with `LSHandlerRank = Alternate` and there is no onboarding/default-handler flow, so double-click only opens OfficePeek if the user has chosen it (or no rival app exists). README’s top line and feature list omit PDF viewing (`pdfKit`) and legacy `doc/xls/ppt` QuickLook preview, both advertised in `RELEASE_NOTES.md`.
  - **Version drift (lead-confirmed, cross-ref):** `Sources/OfficePeek/Views/WelcomeView.swift:60` hardcodes `Text("v0.9.0")` while app is v0.11.1 (`Info.plist:22`). This is the most visible user-facing version inconsistency.
  - No arch requirement in README for the single-arch artifact (PRES-4); README:40 “最新 `OfficePeek-x.x.x-macOS.zip`” matches current naming.
- **Suggested fix:** remove `docs/` from `.gitignore` (or move specs/plans under tracked `docs/`), update the dependency path/file names/checklists; add a version single-source (e.g. `MarketingVersion` file read by build script, or CI check) and replace the WelcomeView literal; correct README’s Finder-association/PDF wording.

### PRES-17 — CI supply-chain hygiene: mutable dependency ref + persisted credentials in the write-token release job

- **Severity / confidence:** P3 / high (configuration facts), security impact conditional.
- **Location:** `.github/workflows/release.yml:28-29` (`contents: write` for the whole job), `:55-65` (checkout defaults `persist-credentials: true`; JZOfficeKit pinned to mutable **tag** `v0.23.1`), `:73-77` (runs `scripts/build-macos.sh` from that checkout inside the write-token job), `actions/checkout@v4` (mutable major tag), `rustup` unpinned hashes; no `timeout-minutes` in either workflow; `ci.yml` same.
- **Risk:** if the `v0.23.1` tag is moved or the dependency repo compromised, its build script executes with the job’s repo token persisted in `.git/config` (contents: write), allowing pushes/release changes. `GITHUB_TOKEN` is only in the final step’s env, but the persisted checkout credential is in `.git/config` and readable.
- **Suggested fix:** pin JZOfficeKit checkout to the commit SHA for `v0.23.1` (`git rev-parse v0.23.1` = `d95a06316bc496c50cf1cf42bde20f2c1e195cc1` per local checkout), set `persist-credentials: false` on both checkouts, split build (contents: read) and publish (contents: write, environment protected) jobs with artifact hand-off, pin actions by SHA, add `timeout-minutes: 60`/`30`.
- **Good already:** workflow-level `permissions: contents: read` with write only in release job; concurrency groups; `if-no-files-found: error`; SemVer validation of tag/input; SHA-256 file written with bare filename (so `shasum -a 256 -c` works); release build runs tests via `build-app.sh`.

### PRES-18 — `build-app.sh` SDK resolution contradicts `Package.swift`; stale xcframework is silently reused

- **Severity / confidence:** P3 / high (first half lead-confirmed).
- **Location:** `scripts/build-app.sh:14-23` (accepts `../JZOfficeAndroid` or `../JZOfficeViewer` as `JZ_OFFICE_ROOT`), `:27-31` (`if [[ ! -d .../CJZOffice.xcframework ]]`), `Package.swift:29` (only `../JZOfficeKit/viewer-macos`), `:44` (`swift build`).
- **Problems:**
  1. With only a `../JZOfficeAndroid` sibling (the old documented layout), the script says the SDK was found and even builds its xcframework, then `swift test`/`swift build` fail because SwiftPM can only resolve `../JZOfficeKit/viewer-macos`. The fallbacks and the error message (line 21) are misleading/dead. (Lead already confirmed; no need to re-verify.)
  2. The xcframework existence check does not record which JZOfficeKit commit it came from. After bumping the SDK pin (e.g. v0.23.0→v0.23.1), a leftover local/CI-cached `viewer-macos/libs/CJZOffice.xcframework` is reused silently → a locally built “v0.23.1” app links the old native core. CI has no cache today so releases rebuild (correct); local builds are at risk. Also xcframework build is skipped locally if only stale dir remains.
- **Suggested fix:** fail fast unless the Package.swift path exists (or make the dependency path configurable and generate it); write a `.jzoffice-version` marker alongside the xcframework (commit/tag) and rebuild when it differs; consider `swift package resolve` after clearing.

### PRES-19 (minor / not separately numbered) — PresentationView edge: out-of-range slide shows spinner forever

- `PresentationView.swift:80-100`: if `renderer.images[slide]` is nil, slide not in `failedSlides`, `loadError` nil and no placeholder → `ProgressView()` forever. `PresentationSlideRenderer.render` silently returns when `slide > document.pages.count` (`PresentationSlideRenderer.swift:97`) without setting `failedSlides`/`loadError`. `sliderCount`/`startSlide` come from metadata (`AppState.resolvePresentationSlideCount`, possibly a cached/previous read) while the renderer re-parses: if the file changed on disk or metadata pageCount disagrees with the parse, navigation to the last page can hang on a spinner. Low probability; fix by having `show(slide:)` mark out-of-range as failed or clamp to `document.pages.count` and publish a failure; add a test with mismatched `slideCount`.

### PRES-20 (speculative, folded) — HUD timer firing while app is inactive

- `PresentationViewModel.revealHUD` Task is not paused on `NSApp.didResignActive`; after ⌘Tab away, the 2.5 s timeout can call `NSCursor.setHiddenUntilMouseMoves(true)` (and, if laser was just toggled, `NSCursor.hide()`) while another app is key, which may hide the pointer in that app until it moves. Low confidence on actual NSCursor cross-app semantics; consider cancelling the timer on resign-active and re-arming on become-active.

---

## Verified sound (positive evidence)

- **Presentation teardown is idempotent and re-entrancy-safe.** `isTornDown` guards `finish`/`tearDown`/`handleScreenChange`; `windowWillClose` → `finish`; `tearDown` removes the local event monitor and screen observer, calls `viewModel.finish()`, clears delegate before `orderOut/close`, so `window.close()` cannot re-enter `windowWillClose`; `AppState.endPresentation` guards `isPresenting` and nils `activePresenter` before `dismiss()`, so the `onExit` → `endPresentation` → `dismiss` cycle does not double-dismiss (asserted by test, dismissCount == 1).
- **Event monitor cleanup and targeting.** Monitor closure captures `[weak self]`; only events whose `event.window` is exactly the presentation window are consumed; non-matched events are returned unchanged, so Cmd-modified shortcuts, Cmd+Q/W/Tab pass through (`PresentationKeyMap` returns nil for `.command/.control/.option`; unit-tested). `MonitoredPresentationEvent` avoids passing `NSEvent` across actor boundary; `MainActor.assumeIsolated` matches AppKit’s main-thread monitor callbacks.
- **Cursor hide/unhide pairing.** `isCursorHiddenByLaser` guard + `finish()` fallback (idempotent) is correct and tested; HUD timer cancellation on `finish`/`hideHUD` is correct; Task captures `[weak self]`; `Task.isCancelled` checked after sleep. (`hideUntilMouseMoves` is not counted, correctly.)
- **Window basics.** `PresentationWindow.canBecomeKey/Main = true`; borderless window frame set to `screen.frame` before/after content; `isReleasedWhenClosed = false` avoids over-release with manual `close()`; `.fullScreenNone` prevents accidental native fullscreen; `acceptsMouseMovedEvents`; `NSHostingView(rootView:)`; target pixel size = `screen.frame × backingScaleFactor`.
- **Screen-change handling in the normal single-screen case.** Observer is main-queue, token removed in tearDown; target screen matched by `NSScreenNumber`; repositions to new frame; exits if screen gone (`finish` → onExit → AppState sync). (Improvement: also update renderer pixel size / `targetScreen` on resolution/scale change.)
- **AppState presentation gating.** PPTX-only + `pageCount > 0` + not presenting; `openDocument`/`closeDocument` end an active presentation first (async record failures call `fallbackToQuickLook` only if still on the same file); double `startPresentation` is ignored; `refreshPresentationAvailability` keeps `canStartPresentation` consistent; search panel dismissed before playing. All covered by `AppStatePresentationTests` (except last-slide assertion, PRES-15).
- **`AppState.resolvePresentationSlideCount`** prefers loaded metadata, falls back to a sync metadata read only for `.pptx`; returns nil for zero pages.
- **Info.plist UTI correctness** (validated with `swift`/`UniformTypeIdentifiers`): all 9 identifiers resolve and map to the expected extensions — `org.openxmlformats.wordprocessingml.document`↔docx, `…presentationml.presentation`↔pptx, `…spreadsheetml.sheet`↔xlsx, `public.comma-separated-values-text`↔csv, `public.tab-separated-values-text`↔tsv, `com.adobe.pdf`↔pdf, `com.microsoft.word.doc`↔doc, `com.microsoft.excel.xls`↔xls, `com.microsoft.powerpoint.ppt`↔ppt. `CFBundleTypeRole=Viewer`, `LSHandlerRank=Alternate`, `CFBundleIconFile=AppIcon` + `Resources/AppIcon.icns`, `LSMinimumSystemVersion 14.0` matches `Package.swift .macOS(.v14)`, `CFBundlePackageType APPL`, `CFBundleExecutable OfficePeek` matches script output. No forbidden/unknown document types.
- **Current version consistency at this tag.** `git tag v0.11.1` → HEAD `8fd8ae2`; `Info.plist CFBundleShortVersionString 0.11.1` / `CFBundleVersion 12`; `RELEASE_NOTES.md` header v0.11.1 and asset name `OfficePeek-0.11.1-macOS.zip`; README dependency says JZOfficeKit v0.23.1; both workflows pin `ref: v0.23.1`; `RELEASE_NOTES` claims for v0.11.1 match JZOfficeKit `CHANGELOG.md` 0.23.1 (horizontal scrollbar on-demand + macOS 26 scroll-page publication crash fix). The bump commit contains only CI/README/notes/plist (source fix lives in SDK) — consistent.
- **Build script mechanics.** `set -euo pipefail`; root path computed from `BASH_SOURCE`; bundle fully rebuilt (`rm -rf` then mkdir); `strip -x` before codesign; zip built from `build/` so archive contains `OfficePeek.app` at top level (not nested); app size ~4.7 MB matches README “数 MB”; CI failure annotation escapes `%`/CR/LF; `mktemp` log path. `build-app.sh` is executable (755).
- **CI basics.** Least-privilege top-level permissions; release job scoped `contents: write`; concurrency cancel for CI; `workflow_dispatch` version regex only accepts clean SemVer; uses `$GITHUB_OUTPUT`/`$GITHUB_ENV` (not direct interpolation for validated values); artifact upload fails if missing; same pinned Rust 1.88.0 + both Apple targets in CI/release; both workflows run the same tested script.
- **Tests (as run).** 54/54 passed in 9 suites (`/tmp/officepeek-review/tests.log`, EXIT:0); fixtures deterministic and self-contained (no network), no date-now dependence in fixture output, temp dirs UUID + `defer` cleanup; state-machine/keymap/scroll-accumulator unit tests are thorough on the documented rules (clamping, blank semantics, Esc priority, digit buffer, modifier pass-through, precise/wheel/momentum).
- **`PresentationViewModel` testability.** Cursor protocol + configurable `hudAutoHideDelay` is a good seam; laser flag, blank HUD suppression, HUD hide-all tested.

---

## Test-quality assessment (summary)

| Area | Status | Notes |
|---|---|---|
| Pure presentation logic (`PresentationSession`, `PresentationKeyMap`, `PresentationScrollAccumulator`, `PresentationStart`) | **Good** | 13 tests, fast, rule-for-rule; mapping table covers keycodes/characters/modifiers. Missing: key-repeat semantics (lives at controller level), non-US layout/spacing edge not needed. |
| `PresentationSlideRenderer` | Adequate | 4 tests: focus+neighbors, eviction, loadError missing, empty deck. Uses real PPTX fixtures; depends on SDK. |
| `PresentationViewModel` | Partial | 6 tests, HUD/laser/blank; no blank→unblank HUD case (PRES-12), no timer cancellation-on-finish assertion beyond cursor counts, only wall-clock timers (PRES-13). |
| `AppState` presentation | Partial | 3 tests, gating/double-start/close-switch; **no `lastSlide`→currentPage assertion**, no start-from-current-page>1, no screen argument, no `resolvePresentationSlideCount` fallback (PRES-15). |
| `PresentationWindowController` / event monitor / `PresentationView` | **None** | Zero coverage; controller has no seam (only real NSScreen/NSScreen.main path), `presenterFactory` fake bypasses it. Main missing coverage in this scope. |
| `OfficePeekApp` / menus / AppleEvents / CLI / window lifecycle | **None** | Untested (headless-hard); at least static/extractable helpers could be tested. |
| Integration / SDK regression (`OfficePeekTests.swift`, 969 lines) | Heavy | 24 tests assert JZOfficeKit internals (fills, merges, exact text, pixel colors); expensive fixtures (1,846-line TestFixtures) but fast (~0.3 s warm). Brittle to dependency upgrades; coupling risk. `Task.sleep(20ms)` mtime race at `:584`. |
| `DocumentRoutingTests` | Good | Matrix is strong; `allowedContentTypes` only checked non-empty (`:61`) — no plist↔router check. |
| `ThemeTests` | **Tautological** | 3 tests restate literals/`_ =`; no regression value (PRES-14). |
| Flakiness | Low-medium | Only 3 wall-clock sleeps; margins 3×/6.7×; `Task.sleep` mtime. No network. UUID temp isolation good. |
| Parallelism | OK | Swift Testing parallel; tests use isolated temp dirs; global `NativeCore` cache evicted per unique path. `@MainActor` tests interleave at awaits but each owns its AppState. |

**Most valuable additions:** (1) controller/event-router seam tests + repeat-key test; (2) assert last-slide sync and startSlide>1 in AppState tests; (3) deterministic clock for HUD tests; (4) plist↔router consistency + menu duplicate-shortcut check in CI; (5) Info.plist version == tag check in release workflow.

---

## Architecture observations

- **Clean split that pays off.** Pure state machine/keymap/scroll/renderer in `OfficePeekKit` (testable, no AppKit); AppKit/SwiftUI glue in `Sources/OfficePeek/Presentation`; `AppState` talks to the controller only through `PresentationPresenting` + injectable factory. `MonitoredPresentationEvent` is a deliberate, correct Swift-6-concurrency boundary. This is the strongest part of the design.
- **Testability stops at the window boundary.** `PresentationWindowController.init?` reaches `NSScreen.main`/`NSScreen.screens`, creates a real `NSWindow`, and installs AppKit observers inline; `show()`/`tearDown()` mix five side-effecting systems (presentation options, event monitor, screen notifications, NSApp activation, window). That is why the most bug-prone code (window lifecycle, event routing, screen changes, fullscreen) has 0 tests. A small `PresentationSystemUI` protocol + pure `route(event, targetWindowID)` function would make almost all of the findings above testable without real windows.
- **`AppState.objectWillChange` mirroring** via `previewController.objectWillChange.receive(on: RunLoop.main)` seems to exist to make SwiftUI `.commands` re-evaluate; works, but it means every scroll-page change re-evaluates the app scene/commands. Acceptable; a narrower publisher (only fields referenced by menu state) would reduce churn.
- **Menu construction in `App` body is the whole file's command surface** (~110 lines) with state read from a singleton; no menu-state unit tests. Consider extracting a pure `MenuState(appState)` for enablement truth-table testing.
- **`PresentationLaunchRequest`** carries `[Int: NSImage]` placeholders and an `NSScreen?` across the factory boundary (all main-actor; fine, not Sendable). The request is a nice value type; adding `startScreen: ScreenDescriptor` would avoid holding NSScreen in a long-lived request.
- **Release process is manual-bump based** (commit `chore(release): prepare x.y.z` edits plist + notes), while workflow independently derives a version from the tag — two sources of truth with no check. Make the plist/build script consume the tag version, or make the release workflow read the plist and assert equality.
- **docs/superpowers in `.gitignore`** means the planning/spec corpus lives outside the repo’s provenance. If it is meant to be reviewed/retained, track it (perhaps `docs/` minus build output); otherwise the review should not rely on it.

---

## Suggested fix order (for the lead’s synthesis)

1. **PRES-1** key repeat (small, high user impact) — likely one-line guard + test.
2. **PRES-2/3/4/5** release pipeline correctness (version injection+gate, single trigger, universal binary, fail-loud+verify codesign) — a coherent release-hardening PR with workflow lint checks.
3. **PRES-6/7/8** window lifecycle/space/shortcut issues — need short manual repro; fix controller seams at the same time (PRES-15) to lock them.
4. **PRES-12/13/14/15** test quality & determinism.
5. **PRES-9/10/11/16/17/18** polish/docs/supply chain.

---

## Evidence appendix (commands run; repo untouched)

- Read all in-scope files (line numbers are from the current working tree at HEAD 8fd8ae2).
- `git status --short --branch` → clean `main...origin/main`; `git rev-parse HEAD` → `8fd8ae2…`; `git tag --sort=-v:refname | head` → v0.11.1 …; `git log`/`git show b8ea18e` (release prep: only RELEASE_NOTES + Info.plist); `git diff v0.11.0..v0.11.1 -- '*.swift'` → empty (fixes live in JZOfficeKit v0.23.1 per its `CHANGELOG.md:1-10`).
- `file .build/release/OfficePeek` → `Mach-O 64-bit executable arm64`; `lipo -archs` → `arm64`; xcframework `lipo` → `x86_64 arm64`; sizes: app binary 4.7 MB, SDK zip 2.1 MB.
- `swift /tmp/uti_check.swift` → all 9 Info.plist UTI IDs and extension mappings valid (table in “Verified sound”).
- `git ls-files docs` → 0; `git check-ignore -v docs/superpowers/specs/2026-11-24-presentation-mode-design.md` → `.gitignore:9:docs/`.
- `/tmp/officepeek-review/tests.log` → `Test run with 54 tests in 9 suites passed after 0.319 seconds`, `EXIT:0`; no compile errors (2 benign linker search-path warnings).
- `git log --stat`/`git show` for 7b851a3, f701439 (JZOfficeKit sibling rename, README update), b8ea18e, 1676850.
- Not executed: real window presentation/fullscreen/activation flows, release workflow runs (GitHub semantics reasoned), menu bar inspection — these are flagged “needs repro” above.
