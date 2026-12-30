# OfficePeek — Reader UI review (reviewer-ui)

- Repo: `/Users/donglua/proj/opensource/OfficePeek`, branch `main`, HEAD `8fd8ae2` (v0.11.1)
- Scope: `Sources/OfficePeek/Views/*.swift`, `Sources/OfficePeek/Theme/*.swift`; App/Kit read for context only.
- Method: read-only static review + one synthetic PDFKit benchmark in `/tmp/officepeek-review/bench` (no repository file modified).
  Benchmark: 600-page, 897 KB text PDF generated with CoreGraphics on this machine.

## Prioritized summary

| ID | Sev | Finding | Primary location | Confidence |
|----|-----|---------|------------------|------------|
| UI-1 | **P1** | PDF search calls `PDFDocument.findString` synchronously on the main actor **on every keystroke** (no debounce/async/cancel); measured 517 ms for typing `p` (27,600 matches) on a 600-page PDF | `PDFKitReaderView.swift:200-223`, `:345-348` | high (measured) |
| UI-2 | P2 | `PDFDocument(url:)` + `pageCount`/unlock run synchronously on the MainActor inside `load(url:)` (197 ms on the 600-page benchmark; worse for large/network PDFs) | `PDFKitReaderView.swift:57-84` | high (measured) |
| UI-3 | P2 | Closing a document or switching to PDF/QuickLook leaves the parsed `OfficeDocument`, decoded `imageCache`, `metadata`, `outline` retained in the app-lifetime `previewController`; `onDisappear` only closes `imageLoader` | `DocumentReaderView.swift:47-51`, `AppState.swift:201-212`, JZOffice `OfficePreviewView.swift:523-526` | high |
| UI-4 | P2 | A full-parse failure after metadata read succeeds never falls back to QuickLook: `OfficePreviewView.onError` is never wired, so user gets an unactionable red error and sidebar spins forever | `DocumentReaderView.swift:47-50`, `AppState.swift:153-168`, JZOffice `OfficePreviewView.swift:425-435,622-626` | medium-high |
| UI-5 | P2 | Recent-card quick-action chips are `.onTapGesture` controls nested inside the card's outer `Button` label and are hidden with `.opacity(0)` (still hit-testable); invisible top-left hit region, unreliable nested gesture, not keyboard/VoiceOver reachable | `RecentFileCardView.swift:68-99,160-177,244-267` | medium-high |
| UI-6 | P2 | Duplicate shortcuts between toolbar/view and menu bar (`⌘F`, `⌘-`, `⌘0`, `⌘=`, `⌘E`, `⌘O`): menu bar wins, so `⌘F` (bound to always-`presentSearch()` in the menu) does not toggle/close the search that the toolbar button claims to toggle | `DocumentReaderView.swift:291-337,358-362`; `OfficePeekApp.swift:63-72,86-90,139-157`; `WelcomeView.swift:85` | medium |
| UI-7 | P2 | Welcome page hard-codes the version string `v0.9.0` while the app/Info.plist is `0.11.1` | `WelcomeView.swift:60`; `Resources/Info.plist:22` | high |
| UI-8 | P3 | QuickLook records for unsupported extensions (e.g. `.txt`, `.rtf`) show a bogus blue **DOCX** badge in the recent list (fallback format `.docx` leaks into `badgeLabel`) | `RecentFileCardView.swift:197-202`; `RecentFilesStore.swift:294-302`; `DocumentRouting.swift:123-128` | high |
| UI-9 | P3 | Reader view identity is not keyed by file: `@State` (outline selection, docx tab, PDF password, page-jump popover) survives document switches, e.g. wrong outline row highlighted in the next DOCX, previous locked PDF's password kept in the field | `OfficePeekApp.swift:170-187`; `DocumentSidebarView.swift:25-26,219-222`; `PDFKitReaderView.swift:421-422` | high (logic) |
| UI-10 | P3 | `formattedFileSizeString()` performs a synchronous `FileManager.attributesOfItem` in the sidebar **body** on every re-render (every page change/zoom tick, since the controller is `@ObservedObject`) | `DocumentSidebarView.swift:474-480` (called `:265,:376,:423`) | high |
| UI-11 | P3 | Page-jump accepts any `Int`; for JZOffice out-of-range values are silently ignored (`previewController.jumpToPage` guards 1…pageCount) yet the popover closes with no feedback; PDF clamps, so behaviour differs by mode | `DocumentReaderView.swift:255-271`; JZOffice `OfficePreviewView.swift:113-114` | high |
| UI-12 | P3 | PDF zoom state is clamped to 0.25…5.0 while auto-fit can be outside that range: A0-sized page auto-fit ≈0.2 is reported as 25%, and the first “zoom out” sets `scaleFactor = 0.25`, i.e. enlarges the page | `PDFKitReaderView.swift:36-38,175-181,137-145` | medium |
| UI-13 | P3 | PDF search bar has no `.onExitCommand`/local Esc handler (the Office search bar in JZOffice does); its help says “关闭查找栏 (Esc)” but with the TextField focused Esc may be consumed by the field editor | `PDFKitReaderView.swift:335-413` (help `:399`), vs JZOffice `OfficePreviewView.swift:1982-1984` | medium |
| UI-14 | P3 | Accessibility gaps: icon-only PDF search buttons have no `accessibilityLabel` (only `.help`), quick-action chips have no label/button role, FormatBadge white-on-`pptxPrimary`/`xlsxPrimary` contrast ≈3.3:1 / 3.2:1 at 10 pt bold (fails WCAG AA 4.5:1); BrandLogo duplicate announcement | `PDFKitReaderView.swift:369-400`; `RecentFileCardView.swift:244-267`; `FormatBadgeView.swift:46-55`; `ThemeColor.swift:18-25` | high (contrast computed) |
| UI-15 | P3 | “刚刚 / N 分钟前” recency text is evaluated at body time only; no timer, so it stays stale indefinitely while the Welcome page is visible (`Date()` inside body also makes it nondeterministic) | `RecentFileCardView.swift:282`; `RecentFilesStore.swift:61-90` | high |
| UI-16 | P3 | Search-results list only scrolls `.onChange(of: currentMatchIndex)`; a new query that resets index to 0 from 0 keeps a stale scroll offset, hiding result 0 | `OfficeSearchResultsView.swift:43-48` | medium |
| UI-17 | P3 | PPTX sidebar `ForEach` row trigger is `.onAppear` only; if the list is reused for a new PPTX with the same number of pages (no metadata-nil frame) thumbnails are never requested again. Depends on SwiftUI coalescing of `metadata = nil` → `ProgressView` → list | `DocumentSidebarView.swift:156-175`; `PageThumbnailCache.swift:15-20,45` | low-medium |
| UI-18 | P3 | `onDrop` returns `true` whenever a provider exists even if `loadItem` later yields nothing → drop is accepted with no visible effect; directories/non-file URLs also accepted silently | `DropOverlayView.swift:66-88`; `DocumentReaderView.swift:384-388` | medium |
| UI-D1 | P2 | *(pinned JZOfficeKit dependency)* `.task(id: fileURL)` does not check `Task.isCancelled` after the detached parse; rapid A→B switching (or closing while loading) lets A's late result overwrite B's state and leaks an `imageLoader` whose view already disappeared | JZOffice `OfficePreviewView.swift:517-519,576-627` (call site `DocumentReaderView.swift:47-50`) | high (logic) |

> P0 = crash/data loss; P1 = high-impact functional/perf bug in normal use; P2 = moderate; P3 = minor / low-risk. Items marked “medium/low” are explicitly not GUI-verified.

---

## Detailed findings

### UI-1 — P1 — PDF full-text search blocks the main thread on every keystroke

- **Location**: `Sources/OfficePeek/Views/PDFKitReaderView.swift:200-223` (specifically `:212` `doc.findString(...)`, `:216` highlights) and `:345-348` (TextField binding setter calls `controller.performSearch($0)` for every character).
- **Trigger**: open a text-heavy / multi-hundred-page PDF, press ⌘F and type “payment” (or any common single letter).
- **Evidence**: `PDFSearchBarView` binds the TextField with `set: { controller.performSearch($0) }`; `performSearch` on the `@MainActor` controller runs `doc.findString(trimmed, withOptions: [.caseInsensitive])` synchronously with no debounce, no Task, no cancellation, no result cap, then assigns **all** matches to `pdfView.highlightedSelections`.
  Measured on this machine (temp synthetic 600-page, 897 KB PDF, `bench/timepdf2.swift`):
  - `findString("p")` → **517 ms**, 27,600 matches
  - `findString("pa")` → 19 ms, 1,200 matches; `findString("pay")` → 6 ms, 600 matches
  - `PDFDocument(url:)` → 197 ms (see UI-2); assigning 27,600 `highlightedSelections` took 4.6 ms (`bench/timehighlight.swift`), so the freeze is the `findString` scan.
  On a 3,000-page PDF the first keystroke scales to multiple seconds; the window is unresponsive in between (no spinner, no cancel).
- **Suggested fix**: debounce ~200-250 ms; run the scan off the MainActor (either a background `PDFDocument`/`PDFSelection`-free scan path via PDFKit’s async `beginFindString(_:withOptions:)` + notifications, or at minimum a serial background queue on a second `PDFDocument` created there), store a generation token and cancel/discard stale searches; cap result count (e.g. first 1,000) and only set highlights for the capped list; optionally show `isSearching` state.

### UI-2 — P2 — Synchronous `PDFDocument` load and unlock on the MainActor

- **Location**: `Sources/OfficePeek/Views/PDFKitReaderView.swift:57-84` (`PDFDocument(url:)` at `:62`, `doc.isLocked`, `doc.pageCount`), `:102-124` (`unlock(withPassword:)`), called from `AppState.openDocument` at `AppState.swift:169-177` (line 171) and from the password prompt.
- **Trigger**: open a large PDF, a PDF on a network volume, or an encrypted PDF (unlock runs on main); the window stops responding while the document opens.
- **Evidence**: measured 197 ms for a 600-page / 897 KB text PDF (`bench/timepdf.swift`); real scanned PDFs are orders of magnitude bigger. The function is called synchronously from `openDocument`, so the main runloop is blocked before the PDF view even appears; there is no busy state. `unlock(withPassword:)` is also main-actor synchronous.
- **Suggested fix**: make `load`/`unlock` async: create/open the `PDFDocument` in a `Task.detached` (PDFKit documents are not thread-safe, so create and own it on the worker then hand it over; do not touch an attached `PDFView` from that context), publish the result back on MainActor with a loading state, and generation-token stale-result checks. For unlock, the password submission can await the off-main unlock.

### UI-3 — P2 — Closing/switching away from an Office document retains its parsed document and decoded image cache

- **Location**: `Sources/OfficePeek/Views/DocumentReaderView.swift:47-51` (OfficePreviewView lifetime), `Sources/OfficePeek/App/AppState.swift:201-212` (`closeDocument()`), JZOffice dependency `OfficePreviewView.swift:523-526` (`onDisappear`).
- **Trigger**: open a large PPTX/DOCX, then press ⌘W / “返回主页”, or open a PDF/QuickLook file. Memory does not drop to the welcome baseline.
- **Evidence**: `AppState.closeDocument()` only calls `previewController.dismissSearch()`/`clearSelection()`; it never clears `document`, `imageCache`, `metadata`, `outline`, `imageLoader`, `currentFilePath`. `OfficePreviewView.onDisappear` only does `controller.imageLoader?.close(); controller.imageLoader = nil` — it does not nil `controller.document`/`imageCache` (the cache is only cleared at the *start of the next* `loadDocument`, JZOffice `:585`). `AppState` and its `previewController` live for the whole app, so a closed 50 MB deck keeps its full parsed model plus every decoded CGImage resident until another Office file is loaded. `AppState.closeDocument` does clear `pageThumbnailCache`, which highlights the omission for the preview controller.
- **Suggested fix**: add a public `reset()`/`teardown()` to `OfficePreviewController` that nils document/imageLoader/imageCache/metadata/outline (and resets page state), and call it from `closeDocument()` and when leaving `.jzOffice`; or create a fresh controller per opened document. Also check the in-flight load case (UI-D1): `onDisappear` should cancel and the loader should be closed in `defer`.

### UI-4 — P2 — Full-parse failure after metadata read success never reaches QuickLook fallback

- **Location**: `Sources/OfficePeek/Views/DocumentReaderView.swift:47-50` (constructs `OfficePreviewView(fileURL:controller:)` without `onError`), `Sources/OfficePeek/App/AppState.swift:153-168` (fallback only when `recentStore.recordOpened` returns nil), `Sources/OfficePeek/Views/QuickLookFallbackView.swift:41-46,69-76`; dependency JZOffice `OfficePreviewView.swift:425-435,622-626`.
- **Trigger**: a DOCX/PPTX/XLSX whose lightweight metadata path (ZIP headers / small parts) succeeds but whose full `parseDocument` fails (e.g. corrupt `word/document.xml`, atypical package structure). `recordOpened` succeeds (metadata ok) → no fallback; `OfficePreviewView` catches the error into `controller.errorMessage` and shows `⚠️ <message>` in red.
- **Evidence**: `OfficePreviewView` exposes `onError: ((Error) -> Void)?` but `DocumentReaderView` never passes it; `AppState.fallbackToQuickLook` is only reached from `recordOpened == nil`. In the error branch (`OfficePreviewView.swift:425-435`) there is no button at all; the sidebar (`controller.metadata == nil`) stays on the `ProgressView` branch (`DocumentSidebarView.swift:54-63`) forever. This defeats the “parse failure → QuickLook fallback” path the `DocumentFallbackReason.parseFailed` enum and banner were built for.
- **Suggested fix**: pass `onError: { error in appState.fallbackToQuickLook(for: fileURL, message: error.localizedDescription) }` into `OfficePreviewView` (or have AppState observe the controller error), and add a “用默认应用打开 / 切换系统预览” action to the error state. Sidebar should show error/empty instead of a spinner once loading ends.

### UI-5 — P2 — Recent-card quick-action chips: nested tap gesture inside the card Button, invisible but hit-testable, not accessible

- **Location**: `Sources/OfficePeek/Views/RecentFileCardView.swift:68-99` (card is a `Button(action: onOpen)`), `:160-177` (chips in its label, `.opacity(isHovered ? 1 : 0)` at `:176`), `:244-267` (`quickActionChip` uses `.onTapGesture` + `.help`, no Button/accessibilityLabel), `:97-99` `.onHover`.
- **Trigger**: (a) pointer is already over the card when it appears / keyboard or assistive activation → `isHovered == false`, the 2×24 pt pin/folder chips at top-left are visually absent but still receive hits — clicking there can pin/remove-from-view or reveal in Finder instead of opening the doc. (b) while hovered, click the pin/folder chip: the gesture is a child `onTapGesture` inside an enclosing SwiftUI `Button` label — gesture resolution is not guaranteed; in the common case the outer Button still opens the document, so the visible chip appears broken. (c) Tab/VoiceOver only see the single outer “open” button; the chips are not exposed at all.
- **Evidence**: SwiftUI `.opacity(0)` does not disable hit testing (needs `.allowsHitTesting(false)` or conditional insertion). `.help` is only a tooltip, not an accessibility label/role. Context-menu duplicates pin/reveal, so function is recoverable, but the ~48×24 pt hover-strip is an invisible hazard. I did not run a pointer experiment (medium confidence on which handler wins; the opacity/hit-test and a11y facts are certain).
- **Suggested fix**: move the chips out of the Button’s label into an `.overlay(alignment: .topLeading)` sibling layer built from real `Button`s, gate them with `if isHovered` or `.allowsHitTesting(isHovered)`, add `accessibilityLabel`; alternatively put quick actions only in the context menu and remove the hover chips.

### UI-6 — P2 — Duplicate keyboard shortcuts: toolbar/view shortcuts shadowed by menu-bar commands; ⌘F does not toggle closed

- **Location**: `DocumentReaderView.swift:291` (⌘-), `:303` (⌘0), `:312` (⌘=), `:337` (⌘F), `:361` (⌘E); `OfficePeekApp.swift:86-90` (⌘F → `appState.presentSearch()`), `:63-72` (⌘E), `:139-157` (⌘=/⌘-/⌘0); `WelcomeView.swift:85` (⌘O) vs `OfficePeekApp.swift:49-53`.
- **Trigger**: press ⌘F while the Office search field is open (or ⌘O from Welcome). The toolbar Find button implements toggle (`if isActiveSearchPresented { dismissSearch() } else { presentSearch() }`) but the main-menu “在文档中查找…” always calls `presentSearch()`. AppKit matches main-menu key equivalents first, so the menu handler wins and ⌘F leaves the search open (only Esc/X closes); the ⌘E inside the “更多” menu duplicates the menu-bar ⌘E, and Welcome’s ⌘O duplicates the app menu ⌘O.
- **Evidence**: both sets of `.keyboardShortcut` declarations exist in the committed code; `appState.presentSearch()` is idempotent and has no toggle. Whether both handlers could fire (double action) is not verified; either way the duplicate bindings are ambiguous and the toolbar shortcuts are effectively dead/decoration.
- **Suggested fix**: one owner per shortcut. Make the menu commands the single source (`appState.toggleSearch()` for ⌘F), remove `.keyboardShortcut` from the toolbar item(s)/Welcome button and keep them in `.help` (or use `.keyboardShortcut` only on the menu). Add a test around a single `toggleSearch()` entry point.

### UI-7 — P2 — Welcome page shows a hardcoded stale version `v0.9.0`

- **Location**: `Sources/OfficePeek/Views/WelcomeView.swift:60`; truth `Resources/Info.plist:21-22` (`CFBundleShortVersionString` = `0.11.1`), `RELEASE_NOTES.md:1`.
- **Trigger**: every launch — the Welcome header reads “OfficePeek v0.9.0” on a 0.11.1 build.
- **Evidence**: literal `Text("v0.9.0")`; bundle version is 0.11.1 and the release notes are v0.11.1.
- **Suggested fix**: read `Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")` (with a small wrapper/fallback), and add a test or a script check that the string is not hard-coded. (This also removes one more version-drift point.)

### UI-8 — P3 — Unsupported-extension QuickLook records get a “DOCX” badge in recent cards

- **Location**: `RecentFileCardView.swift:197-202` (`DocumentRouter.badgeLabel(for: item.fileURL, fallbackFormat: item.format)`), `RecentFilesStore.swift:294-302` (`fallbackFormat = .docx` for any non-ppt/xls ext), `DocumentRouting.swift:101-128` (unknown ext → `fallbackFormat.rawValue`).
- **Trigger**: drop a `.txt`/`.rtf`/`.odt` (opened via QuickLook by design, `DocumentRouting.swift:84-88`), then return to Welcome: the card shows a blue **DOCX** badge although the sidebar/banner says “系统预览模式（.txt）” and its page summary says “系统预览”.
- **Evidence**: `recordOpenedNonOffice` maps all unknown extensions to `.docx`; `badgeLabel` returns the fallback for unknown ext; `FormatBadgeView.tintColor` is `quickLookPrimary` but label/kind remain DOCX.
- **Suggested fix**: preserve the real extension (add `fileExtension`/badge label to `RecentFileRecord`, or pass `DocumentRouter.badgeLabel(for:)` without the DOCX fallback), or derive the badge label from quickLook ext and use the quickLook tint.

### UI-9 — P3 — Reader `@State` survives document switches (no `.id(fileURL)`)

- **Location**: `OfficePeekApp.swift:170-187` (`if let fileURL` branch, no `.id(fileURL)`), `DocumentSidebarView.swift:25-26` (`docxTab`, `selectedOutlineBlock`), `:219-222` (reset only in `onChange(of: fileURL)` inside `docxInspector`), `PDFKitReaderView.swift:421-422` (`password`), `DocumentReaderView.swift:16-18` (`isDragTargeted`, `showPageJumpPopover`, `pageJumpInput`).
- **Trigger**:
  - DOCX A (outline, click row blockIndex 5) → PPTX → DOCX B whose outline contains blockIndex 5: `onChange` does not fire on re-insertion, so block 5 is shown highlighted in the new document (and `docxTab` may resume on “文档信息”).
  - Always `isLocked` PDF A: type a wrong password → drag locked PDF B: `reset()`→`load()` happen in one runloop turn so the prompt view stays the same identity; the password field still contains A's password (the error text is cleared).
  - Drag a doc while the page-jump popover is open: popover/input state carries over.
- **Evidence**: `DocumentReaderView` lives under the same `_ConditionalContent` branch for every file, so SwiftUI preserves its `@State` tree; sidebar `@State` is on `DocumentSidebarView` (never removed on switch); `onChange(of: fileURL)` only observes while `docxInspector` is installed. Consequence is modest but clearly wrong selection/privacy residue.
- **Suggested fix**: `.id(fileURL)` on `DocumentReaderView` (or at least on the sidebar/password prompt), or add `.onChange(of: fileURL)` at `DocumentReaderView` level resetting child state; reset `password`/`pageJumpInput` in a common `onChange`.

### UI-10 — P3 — Sidebar body does synchronous disk I/O on every re-render

- **Location**: `DocumentSidebarView.swift:474-480` (`formattedFileSizeString` → `FileManager.default.attributesOfItem`), called from `:265` (`docxInfoScroll`), `:376` (`pdfInfoScroll`), `:423` (`quickLookInfoScroll`).
- **Trigger**: PDF scroll/page turn or pinch zoom (both mutate `pdfController.currentPage`/`zoom` → `@ObservedObject` invalidation of `DocumentReaderView` and the sidebar), or DOCX outline hover/picker changes. Each body evaluation issues a `stat` for the file. On SMB/AFP/network volumes or spun-down disks this can stall the main thread and it happens once per scroll tick (PDF page changes), not once per document.
- **Evidence**: the call is inside computed view builders, not in a `.task(id: fileURL)`; `DocumentReaderView` re-renders on every controller change (it observes both `appState` and `controller`; AppState also relays `pdfController.objectWillChange`). Zoom changes are emitted continuously during a pinch (`PDFViewScaleChanged` → `syncZoomFromView`).
- **Suggested fix**: memoize the formatted size per file (cache keyed by `fileURL` updated in `.task(id: fileURL)`), or capture it once when the route changes instead of reading attributes in `body`.

### UI-11 — P3 — Page-jump silently ignores out-of-range input (and behaves differently for PDF)

- **Location**: `DocumentReaderView.swift:255-271` (TextField + Int parsing; both `onSubmit` and “跳转” close the popover unconditionally); JZOffice `OfficePreviewView.swift:113-114` (`guard pageNumber >= 1 && pageNumber <= pageCount else { return }`); `PDFReaderController.jumpToPage` clamps (`PDFKitReaderView.swift:128-135`).
- **Trigger**: type `0`, `-3`, `999` or non-numeric text; press Return. Popover closes. In PDF mode 999 jumps to the last page; in JZOffice it does nothing at all; `0`/negative do nothing anywhere. No validation message, no field error.
- **Evidence**: `Int(...)` accepts any integer; the popover is dismissed regardless; Office controller rejects silently.
- **Suggested fix**: validate `1...activePageCount` before closing, clamp consistently (or show an inline error and keep the popover open); disable the button for invalid input; focus the field on appear.

### UI-12 — P3 — PDF zoom clamps the reported auto-fit factor to 0.25…5.0; zoom-out can enlarge a huge page

- **Location**: `PDFKitReaderView.swift:36-38` (`clampedZoom` 0.25…5.0), `:175-181` (`syncZoomFromView` stores `clampedZoom(scaleFactor)`), `:137-145` (`setZoom` sets `autoScales = false` and absolute `scaleFactor`).
- **Trigger**: open a very large-format PDF (poster / A0, e.g. 3370 pt wide) in a ~700 pt viewport → auto-fit scaleFactor ≈ 0.19 → `zoom` is published as 0.25 and toolbar shows “25%” while the actual rendering is 19%. Clicking “−” calls `setZoom(0.0)` → clamped 0.25 → `autoScales = false`, `scaleFactor = 0.25` → the page gets **larger**. Symmetric for tiny pages where auto-fit > 5.0 (shows 500%, “+” does nothing).
- **Evidence**: pure logic visible in the clamp and the absolute-scale `setZoom`; typical A4/Letter fit lands ~0.8–1.3 so this only bites edge page sizes. Confidence medium (auto-fit factor depends on PDFKit layout; not run on a GUI).
- **Suggested fix**: keep the true (unclamped) zoom value for display or drive steps relative to `pdfView.scaleFactor`; raise/lower the clamp or distinguish “fit” from explicit zoom; when `autoScales` is true, label the control “自动(…” and make the first zoom step relative to the current factor.

### UI-13 — P3 — PDF search bar lacks Esc handling although its help promises it

- **Location**: `PDFKitReaderView.swift:335-413` (no `.onExitCommand`; help at `:399`), compare JZOffice `OfficeSearchBarView` which adds `.onExitCommand { controller.dismissSearch() }` (`OfficePreviewView.swift:1982-1984`); app menu “关闭查找栏” binds `.escape` (`OfficePeekApp.swift:104-108`).
- **Trigger**: open PDF search, type a query, press Esc. The focused TextField/field editor commonly consumes Esc (cancel/end editing); the only explicit handler is the app-menu command, and the sibling Office search bar added its own `.onExitCommand` — implying the menu shortcut alone is not reliable in a focused field. If the menu item does not fire, Esc does nothing and the bar can only be closed by clicking ✕.
- **Evidence**: code asymmetry above; not GUI-verified (medium confidence).
- **Suggested fix**: add `.onExitCommand { controller.dismissSearch() }` to `PDFSearchBarView` (and set `.focused` on appearance like the Office bar does), plus a local `keyboardShortcut(.cancelAction)` fallback.

### UI-14 — P3 — Accessibility gaps in the new UI

- **PDF search bar buttons** (`PDFKitReaderView.swift:369-400`): previous/next/close are `Image(systemName:)`-only `Button`s with `.help` (a tooltip, not the accessibility name). VoiceOver reads symbol-derived names like “chevron.up”; add `.accessibilityLabel("上一个匹配")` etc.
- **Quick action chips** (`RecentFileCardView.swift:244-267`): no Button role, no accessibility label; covered in UI-5.
- **Format badge contrast** (`FormatBadgeView.swift:46-55` + `ThemeColor.swift:18-25`): 10 pt bold white text on `pptxPrimary` (0.94,0.38,0.12) → computed **3.28:1**; on `xlsxPrimary` (0.10,0.65,0.34) → **3.17:1**; `docxPrimary` ≈4.44:1. WCAG AA for non-large text requires 4.5:1 (large-text exception needs ≥14 pt bold). Darken the badge fills or use dark text for pptx/xlsx.
- **BrandLogoView** (`BrandLogoView.swift:141`): unconditionally announces “OfficePeek” even when adjacent to “OfficePeek” text; add `.accessibilityHidden(true)` for decorative uses.
- Also no `.accessibilityLabel` anywhere else in `Views/` (grep shows only BrandLogoView) — icons in headers are decorative, but the PDF bar and hover chips are interactive.

### UI-15 — P3 — Relative open time never refreshes

- **Location**: `RecentFileCardView.swift:282` (`Text(item.relativeLastOpenedText())`), `RecentFilesStore.swift:61-90` (uses `Date()` default).
- **Trigger**: leave the app on the Welcome page for an hour: every card still says “刚刚”. Opening a file changes the record and re-evaluates, but nothing else does.
- **Evidence**: computed inline in `body`; no timer/`TimelineView`. The time is also `Date()`-dependent in body, so snapshot tests would be nondeterministic (existing tests pass an explicit `relativeTo:`).
- **Suggested fix**: use `TimelineView(.periodic(from: .now, by: 60))` around the timestamp or store a “now” updated on a timer; pass a fixed reference date in previews/tests.

### UI-16 — P3 — Search results scroll position not reset for a new query

- **Location**: `OfficeSearchResultsView.swift:43-48`.
- **Trigger**: search “e” → scroll the results list to item 20 by hand → edit the query to “ea” (new result set, `currentMatchIndex` set to 0 when it was already 0) → `.onChange(of: currentMatchIndex)` does not fire, so the list keeps the old scroll offset and the first (current) match may be off-screen.
- **Evidence**: `performSearch` sets `currentMatchIndex = 0`; onChange only observes the index, not `searchResults` identity. Also when a new query yields *fewer* results the old offset clamps arbitrarily.
- **Suggested fix**: also `.onChange(of: controller.searchResults)` (or a search-generation token) → `proxy.scrollTo(0, anchor: .top)`; the controller has no generation id today, so compare count + first snippet or add one.

### UI-17 — P3 — PPTX sidebar thumbnails depend on `onAppear` being re-fired after every document switch

- **Location**: `DocumentSidebarView.swift:156-175` (`.onAppear { pageThumbnailCache.loadPageThumbnail(...) }`), `PageThumbnailCache.swift:15-20` (`reset(for:)` only clears when path differs), `:45` (skip when image exists).
- **Trigger**: open PPTX A (pages loaded) → open PPTX B with the same page count without leaving the reader. `AppState.openDocument` clears the cache; rows with the same `id: pageNumber` are structurally identical. Re-trigger of `onAppear` relies on an intermediate render with `metadata == nil` (the loading branch) destroying and recreating the list; if SwiftUI coalesces the `metadata = nil` update with the parse result (fast parse / same runloop), the visible rows never call `loadPageThumbnail` and stay on skeleton placeholders. Same-path external edits also keep stale page thumbnails (cache keyed only by path).
- **Evidence**: `.onAppear` is the only load trigger; `reset(for:)` doesn't consider mtime; not GUI-verified (low-medium confidence, depends on render coalescing).
- **Suggested fix**: use `.task(id: fileURL)`/`.task(id: "\(fileURL.path)-\(pageNumber)")` for loading instead of `onAppear`, and include file mtime/size in the cache invalidation key (as `RecentFilesStore` already does).

### UI-18 — P3 — Drop accepts the gesture even if the provider never yields a URL

- **Location**: `DropOverlayView.swift:66-88`; `DocumentReaderView.swift:384-388`, `WelcomeView.swift:45-49`.
- **Trigger**: drag something that advertises `public.file-url` but whose `loadItem` returns nil/unsupported (e.g. a file promise, a stale Finder item): `extractFirstFileURL` returns `true` synchronously, SwiftUI shows the drop as accepted, the overlay disappears and nothing happens — no toast. Directories/`http` URLs are also routed to QuickLook/`openDocument` (only `fileExists` is checked) with a misleading toast for non-files.
- **Evidence**: `return true` after the guard for `providers.first`, regardless of completion; no URL scheme/file-type validation before `onResolved`.
- **Suggested fix**: return false when no provider; validate `url.isFileURL` and `isSupported`/directory in the completion and show a toast; optionally use `.onDropDestination` for async acceptance.

---

## Dependency-side / integration findings (pinned JZOfficeKit v0.23.1, not OfficePeek source)

These live in the sibling `viewer-macos` package the reader embeds. I include them because they are UI-lifecycle issues the OfficePeek views are exposed to, not OfficePeek source defects; if the parent wants only repository-local findings, treat them as integration risk.

### UI-D1 — P2 — In-flight Office parse ignores cancellation: stale document can overwrite newer state, leak image loader

- **Location**: `JZOfficeAndroid/viewer-macos/Sources/JZOffice/Render/OfficePreviewView.swift:517-519` (`.task(id: fileURL) { await loadDocument(from: fileURL) }`), `:576-627` (`loadDocument` — no `Task.isCancelled` after `await Task.detached { parseDocument }.value` at `:590-594`); call site `DocumentReaderView.swift:47-50`.
- **Trigger**: open a large PPTX A (parse seconds) then immediately drag/open a small DOCX B. SwiftUI cancels A’s task but the detached parse keeps going; `loadDocument` never checks cancellation after the await, so when A finishes it assigns `controller.document/metadata/outline/pageCount/currentFilePath` from A **after** B has already applied → the canvas can show A’s content while the title says B (search then searches `currentFilePath` = A). If the user instead switches to PDF or closes while A loads, `loadDocument` creates a new `OfficeImageLoader` and sets it on the controller **after** `onDisappear` already ran → the loader is never closed (threads/files leak).
- **Evidence**: no `Task.isCancelled` guard or generation token between `:592` and `:626`; `onDisappear` (`:523-526`) already executed. `PageThumbnailCache` in OfficePeek *does* guard `!Task.isCancelled` after its awaits — the same pattern is missing here.
- **Suggested fix**: check `Task.isCancelled` after each await (or compare a load generation token) before mutating controller state; if cancelled, close the just-created loader and return; hold loader creation in a `defer`-style cleanup tied to the task.

### Other dependency notes (lower priority, not counted above)
- `OfficeSheetTabs` (`JZOffice .../OfficeSheetTabs.swift:29-52`) hardcodes light-only background (#f4f5f7) and dark text — in dark mode the sheet tabs remain a bright strip; office-wide dark-mode consistency issue.
- `OfficeSearchBarView` keeps showing the previous query's results/counter while `isSearching` is true (stale result list + `selectMatch` on old results during a new query) — `OfficePreviewView.swift:286-316,1924-1939`.
- `OfficePreviewView` search bar is laid out at `.padding(.top, 14).padding(.trailing, 18)` (`:505-513`); OfficePeek hard-codes its results panel at `.padding(.top, 58)` (`DocumentReaderView.swift:78-84`) to sit beneath it — a fragile cross-package layout coupling: any change to the JZOffice bar height/position puts the results panel on top of it.

---

## Verified sound (checked, no actionable issue found)

- **PDF observer lifecycle**: `PDFKitViewRepresentable.Coordinator` stores both `NotificationCenter` tokens, removes them in `stopObserving()` from `dismantleNSView` and in `deinit`; closures capture `[weak self]`; controller holds `pdfView` weakly → no observer or retain-cycle leak (`PDFKitReaderView.swift:288-331`).
- **PDF search index math**: `nextSearchIndex` normalizes negatives/overflow and `focusSelection(searchResults[currentSearchIndex])` is bounded because every mutation of `searchResults` resets `currentSearchIndex` to 0/`-1`; `dismissSearch`/`reset` clear query, results, highlights and selection (`:40-44,190-198,200-223,225-243`).
- **PDF page navigation**: `jumpToPage` clamps to 1…`doc.pageCount` and syncing from the view uses `doc.index(for:) != NSNotFound`; `.pdfKit` branch handles locked / load-error / normal states and disables search & zoom accordingly (`AppState.swift:60-70,116-126`).
- **PDF zoom internal-write guard**: `isUpdatingScaleInternally` is reset in both `setZoom` and `fitWidth`; the scale-change observer hops to the main actor via `Task { @MainActor }`, so no synchronous re-entrancy loop (though clamping is UI-12).
- **Office search state wiring**: `OfficeSearchResultsView` reads only public `OfficePreviewController` state; result click → `selectMatch(at:)` → `updateTargetForCurrentMatch` → jump/highlight; `currentMatchIndex` scroll uses `ScrollViewReader` `.id(index)` correctly; `cellReference` A1 conversion is correct for column ≥ 0.
- **Welcome filtering & sections**: pinned/unpinned (already sorted by store), `ForEach(items)` identified by stable `path`, counts from store; `.task` on cards awaits the store-owned task (scroll-away cancellation does not cancel the shared thumbnail job) — correct use of `.task` with a store cache.
- **Drop plumbing**: drop overlay `.allowsHitTesting(false)`, `isTargeted` bindings, and hopping the `NSItemProvider` completion to `@MainActor` are correct (silent-accept is UI-18).
- **QLPreviewView bridge**: failable init guarded with empty NSView fallback; `updateNSView` compares standardized URLs to avoid redundant reload loops; `dismantleNSView` nils the preview item and calls `close()` (`QuickLookFallbackView.swift:7-33`).
- **Warnings sheet**: bound to `appState.showWarningsSheet`, cleared on `openDocument`/`closeDocument`; warning list `ForEach` uses offset ids safely.
- **Document switch resets that do exist**: `AppState.openDocument` dismisses both searches, clears selection, resets PDF controller, closes warnings sheet, and resets `pageThumbnailCache`; opening a different path clears page images. (The gaps are UI-3/UI-9/UI-17.)
- **Sidebar selection**: PPTX/XLSX selected rows are derived from `controller.currentPage`; DOCX outline jump passes `blockIndex`; `@State` uses only for tab/selected outline/hover.
- **Theme**: adaptive system colours for backgrounds/cards/separators; fixed brand accents intentional; `ThemeTests` assert constant parity (low value but no contradiction found).
- **Welcome empty state / filter empty state / header search** are all mutually reachable and consistent; “重置筛选条件” clears both query and filter.

---

## Architecture observations

1. **PDF state machine lives in a View file.** `PDFReaderController` (`@MainActor`, ~250 lines) is defined inside `PDFKitReaderView.swift`, with `attach(_ view: PDFView)` giving it a weak inline view reference. Only 3 pure helpers are tested; the actual state machine (load→locked→unlock→search→page/zoom sync) is untested and needs a live `PDFView` for `attach`. Extract to `PDFReaderController.swift` (still in OfficePeek target), add a thin `PDFViewProtocol` seam or test the pure transitions (`applyLoaded(pageCount:isLocked:)`, `nextPage(from:)` etc.).
2. **State is split three ways.** `AppState` owns sidebar visibility/warnings/export, `OfficePreviewController`/`PDFReaderController` own page/zoom/search, and views own popover/hover/outline/password state; `AppState.isActiveSearchPresented`/`activeCurrentPage`/`activeZoom` re-derive mode-specific state by switch. This is workable but creates the duplicate-shortcut and state-carryover classes of bugs (UI-6/UI-9); a reader ViewModel or an explicit per-document `id` would simplify.
3. **Declarative/imperative PDF bridge.** `updateNSView` only syncs document identity; everything else (zoom, highlights, page jump) is pushed imperatively through the weak `pdfView`. It works for the current single-controller setup, but any state change while detached (before `attach`, after `dismantle`, during password branch) is silently dropped. Consider passing zoom/search/page as props in `updateNSView` (declarative) or at least re-apply in `attach`.
4. **Hard-coded coupling to JZOffice layout.** `.padding(.top, 58)` for the Office results panel assumes the dependency's search-bar geometry (`OfficePreviewView.swift:505-513`); coordinate/size constants live in another repo.
5. **Version/labels are string literals.** `v0.9.0` (UI-7) is the obvious case; `RELEASE_NOTES`/Info.plist are the source of truth. Derive UI strings from the bundle.
6. **Concurrency stance.** Package is swift-tools 5.9 / Swift 5 mode; several view helpers have Swift 6 migration hazards (non-`Sendable` closures handed to `NSItemProvider.loadItem`; nonisolated `Coordinator` storing a `@MainActor` controller; `Task.detached` results crossing actors). No current runtime failure found, but a Swift 6 strict-concurrency pass will need annotations.

---

## Test-coverage notes

- **PDFReaderController**: only `clampedPage`, `clampedZoom`, `nextSearchIndex` are tested (`Tests/OfficePeekTests/DocumentRoutingTests.swift:160-176`). No tests for `load(url:)` (locked/unlocked/error), `unlock`, `performSearch`, highlight lifecycle, `syncPageFromView`/`syncZoomFromView`, `attach`/`dismantle`, or page/zoom desync; no fixture PDF at all. A generated 2–3 page PDF fixture would unlock most of these.
- **Views**: zero tests (no ViewInspector/UI/snapshot tests). Untested: `OfficeSearchResultsView.cellReference`/`locationLabel` (private; pure functions — make static/internal and test), `DropOverlayView.extractFirstFileURL` URL/data/NSURL branches + rejection, `DocumentSidebarView` state reset on `fileURL` change, `DocumentReaderView` page-jump validation, keyboard shortcut uniqueness.
- **ThemeTests**: constants compared to duplicated literals (tautology); no contrast/accessibility assertions. Could assert contrast ratios off `ThemeColor` tokens.
- **Recent/Welcome**: store-level filter/pin/count behaviour is tested; the “unsupported ext → DOCX badge” mapping (UI-8) and `loadThumbnailIfNeeded` view-level `.task` lifecycle are not.
- **Suggested additions** (cheap → valuable): (1) a `PDFDocument` fixture test for search clearing/locked flow with a tiny PDF; (2) a `PDFReaderController` state test with a fake view object; (3) `cellReference` column 26/27 cases (AA/AB) and `locationLabel` region cases; (4) a “document switch clears view state” test only possible after refactoring to `id(fileURL)`; (5) a KeyboardShortcut uniqueness lint or an `AppCommand` enum shared by menu and toolbar.

## What was not verified

- No GUI/runtime launch: pointer/hover and keyboard-focus claims (UI-5 nested gesture winner, UI-6 which handler wins, UI-13 Esc) are static/medium-confidence, labelled above.
- UI-12 auto-fit numbers are computed from the clamp logic, not read from a live `PDFView` layout.
- UI-17 depends on SwiftUI update coalescing (not reproduced).
- Benchmark figures are from a synthetic 600-page text PDF (897 KB) on this machine, not from a real user document; absolute times vary, but the synchronous-per-keystroke architecture is the finding.
- The JZOfficeKit source reviewed is the local sibling checkout (`../JZOfficeAndroid/viewer-macos`, symlinked as `../JZOfficeKit`), which the pinned v0.23.1 tag corresponds to as far as the local build is concerned; the dependency-side findings should be re-confirmed against that tag before filing upstream.
