# BelloBox Agent Guide

BelloBox is a macOS utility with a searchable command palette (⌃⌥⌘B), selection
suggestions, favorites, and recent commands. It opens with or without selected
text. A floating toolbar still appears when selecting text in another app:

- **AI**: a popup where a configurable AI rewrites, fixes, summarizes,
  translates, or answers about the text — then copy or replace in place. The AI
  backend is user-supplied: an OpenAI-compatible or Anthropic-compatible endpoint
  (with model listing from `/models`), or the local **Codex app-server**
  (`codex app-server`, no key needed).
- **QR code**: a popup with a live, scannable QR code of the selection and an
  editable text field; copy or save the image.
- **Text tools**: offline utilities — case conversion, encode/decode
  (auto-detecting Base64 / URL / HTML / Hex), pretty-print (auto-detecting JSON /
  XML / HTML / brace code), hashes (MD5 / SHA-1 / SHA-256 / SHA-512), line ops,
  and a Count tab with a model-aware token estimate.
- **Screenshot**: capture an area, window, screen, or scrolling page; annotate
  with pen, arrows, rectangles, highlights, text, crop, opaque masks (fill
  colour + solid/stripes/dots pattern), and a brush eraser that removes only
  the part of an annotation under it; copy/save PNG; run local Mac OCR or
  explicit-confirmation LLM OCR. The popup editor zooms (Fit, Fit Width,
  100%, steps) and scrolls; tall scrolling captures open at Fit Width.
- **Copy Text from Screen**: pick an area and its words, or the QR code that fills it,
  go to the clipboard (Apple Vision, on the Mac). `ScreenTextReader` decides;
  `ScreenTextHUD` confirms without taking the keyboard, and closes after 5 s unless
  hovered. It uses the screenshot overlay through `CaptureOverlayController.onPick`.
  Opt-in shortcut ⌃⌥⌘T. A failed read never touches the clipboard; never log the text.
  DEBUG fixture: `BELLOBOX_E2E_SCREEN_TEXT=<png>` (private pasteboard).
- **Recording**: record an area, window, or screen with configurable audio,
  cursor, click, keystroke, privacy, countdown, and quality defaults, as a
  movie or a silent GIF (movie kept). **Video to GIF** converts a chosen movie
  locally with AVFoundation + ImageIO (`Recording/GIF/GIFTranscoder.swift`).

- **All tools**: opens the palette with the captured selection. Developer tools
  include lossless JSON formatting, comparison, JWT inspection and signature checks, regex, URL/query
  editing, timestamps, cron, JSON/YAML/CSV conversion, snippets, HTTP/cURL, and
  generators. World Clock remains available from the palette and menu.

Live Transcribe (`Transcription/`) is reachable from Home, the menu bar and
the launcher. Start, the opt-in Hold to Talk gesture, and Test Transcription
are explicit microphone actions at the configured OpenAI base URL. HoldDictation
uses a non-activating HUD, buffers during connection, and copies final text on
release. Only paste into the same verified focus target. Keep tests on private
pasteboards. The six-second speech test never copies or pastes. Neither shortcut
nor test keeps replay audio. Never log speech, transcripts or credentials.
The preview only edits a session preference. Capture uses 24 kHz mono PCM16.
Keep unconfirmed turns bounded and retry only those turns on the same gateway.
Replay is in memory only, and WAV/TXT export requires explicit Save. Tests use
a loopback WebSocket and synthetic audio, with no account or microphone needed.

Add commands in `Launcher/LauncherCatalog.swift`; developer tools share
`UtilityWorkbenchModel`/`UtilityWorkbenchView`, with engines in `DeveloperTools`.
The 40 added local tools are defined by `AdditionalUtilityKind` in
`DeveloperTools/AdditionalUtility.swift`; metadata drives examples, menus and
Home groups. Their bounded engines live beside it in Math/Design/Structured/
Text/Security utilities and `JSONCodeTool`. `AdditionalUtilityEditor` and
`AdditionalUtilityVisualView` share the palette/full UI. Options live only in
`UtilityWorkbenchModel.utilityOptions`, and all input/option sizes participate
in the preview gate. HMAC uses a masked `secondInput` key, never persisted.
New tools reserve 232–328 pt per preview according to their controls. Native
menus must use one Text label including the selected value (AppKit drops later
Text children of a menu label). JSON flattening uses typed pointer entries to
preserve empty containers and arrays; code generation never executes output;
XML disables entity resolution and rejects DTDs; Markdown escapes HTML and
never fetches images. No new dependencies are needed.
The second twenty definitions live in `ExtendedUtilityDefinitions.swift` and
reuse those same sessions. `DataWorkshop`, `JSONSchemaTool`, `PlistTool`,
`SQLFormatterTool`, `ProtocolTools`, `CertificateTool`, `QuantTools`, and
`LayoutTools` contain their local engines. JSON Schema is an explicit bounded
2020-12 subset: unknown keywords and remote references are rejected (including
constraints in unused branches); numeric comparisons preserve decimal lexemes,
Unicode length counts code points, and local refs/work are bounded. Merge Patch
follows RFC 7396. Field redaction matches configured names recursively; it does
not claim to discover every secret. Environment values stay literal. Plists use
a fully typed JSON tree to preserve date/data/numeric types and arbitrary keys;
the standard plist DOCTYPE is stripped locally and other DTDs/entities rejected.
SQL formatting never executes or claims to validate SQL; its dialect controls
literal/comment rules. Certificate inspection never evaluates network trust or
revocation. Only public SSH keys/certificates are accepted. Cookie/header fields
remain ordered with duplicates. CSV projection/filtering keeps complete export
data; its table previews 100 rows/30 columns and unique rows compare exact bytes.
New visual previews include a histogram, 64-bit word grid, aspect diagram,
draggable Bézier curve, CSS shadow, and scrolling CSV table. Shadow blur is drawn
by Core Graphics so rasterization preserves the soft edge. Converter directions
follow recognizable selection formats; Use as Input reverses the direction.
Paired editors have independent Paste actions and equal heights; full editors
size from a bounded prefix. Home's developer browser searches all 51 developer
tools by task group.
Existing popup routes remain in `SelectionOverlayController.swift`. The global
shortcut reads AX selection without synthesizing copy; clipboard import is an
explicit palette action. `SelectionRequest` gives an empty immediate AX read
three bounded retries (35, 65, 100 ms) before opening an empty palette, keeping
the source app in focus. Requests are cancelled by another shortcut, a new mouse
down, capture, or an app/window change; the mouse-up hint cannot race them.
`AccessibilityService` captures the source app/window together, reads its focused
element and at most six ancestors, rejects secure fields, and falls back from
selected text to the selected range's parameterized string or a validated UTF-16
slice of AXValue. Before treating an empty focused-control range as authoritative,
it reads `AXSelectedTextMarkerRange` when available: Chromium/Electron message
actions can retain keyboard focus while another element has the document's
selection. Marker types and noncollapsed endpoints are checked before requesting
`AXStringForTextMarkerRange`; both endpoint owners must belong to the captured
window and have an inspectable, unprotected ancestor path (16 elements and a
shared 160 ms validation budget). It never scans other fields or reads a whole
document as a fallback, and never treats a caret or a complete field as selected text.
Only tool IDs are stored in recents/favorites.
`LauncherUsageStore` separately learns explicit tool opens by coarse content
category (JSON, timestamp, URL, JWT, cron, data, cURL, text, or empty). It saves
only category/tool IDs, bounded weights, and last-use times; never selected
text, app identity, URLs, or fingerprints. Four uses can outweigh the default
suggestion; a 30-day half-life reduces old preferences. The bonus is capped
below explicit title matches. `LauncherModel` snapshots scores per selection
so arrow navigation/previews do not teach or reshuffle the current list; a
replacement selection refreshes them. Floating-toolbar opens teach too, without
double-counting palette routes. Rejected oversized inputs do not teach.
Settings → General can reset learned order. DEBUG fixtures and XCTest sessions
using standard defaults keep learning, favorites and recents in memory outside all
preference domains (`belongsToThePersonDuringReview`). Drafts
live for the palette session or until their transferred tool window closes;
pinned comparison text lives until quit.
The compact launcher uses a key-capable non-activating `LauncherPanel` and a
native `LauncherSearchField` with explicit first-responder focus. It dismisses
on outside clicks or loss of key focus, except for its own menus/sheets/children.
`LauncherSelectionContext` caches bounded preview and suggestion metadata once;
inputs over 500 KB are rejected before creating editors and never truncated.
The palette expands exactly one row: the focused command. Down/Up collapse
the previous row and show the newly focused command's preview, so what is
expanded is always what Enter opens; the "Best match" label stays on the top
suggestion whether or not it is focused, and a search focuses (and expands)
its top result while typing keeps working. Every command's expanded row is
interactive (`LauncherInteractivePreview` in `Launcher/LauncherPreviewSessions.swift`):
`LauncherModel.sessions` keeps one session per focused command for the
palette session (it survives arrowing and searching) and drops them all with
the selection. Developer tools reuse `UtilityWorkbenchModel` itself as the
session. Enter transfers the same instance to a persistent native window,
removing it from the palette before palette cleanup so every draft, option,
and in-flight calculation survives; QR reuses `QRCodePopupViewModel`, Text Tools reuses
`TextToolsPopupViewModel`, World Clock the `.preview` planner, and the rest
have small session classes (AI prompt draft, capture permission/modes, a
session copy of the recording options, GIF options, app status).
`LauncherCommandContext` (`Launcher/LauncherHandoff.swift`) carries the draft
out of the palette: QR text, Text Tools category/option, an explicit
`AIHandoff`, a capture mode, recording/GIF options, a Settings category, or a
Home destination; `SelectionOverlayController.runLauncherCommand` routes it.
Preview buttons call `LauncherModel.open(_:customize:)` for a specific action.
Creating or focusing a session never records a use, saves preferences,
touches the clipboard, or sends anything; copy, save, Send (HTTP), an AI
action or prompt, Start Recording, Choose Movie and the system-permission
buttons are explicit user actions. Selections over 64 KB
(`LauncherSelectionContext.fitsPreviewLimit`) get no text session: the row
shows the compact notice with an explicit Open button, and Enter opens the
complete text. Views live in `LauncherToolPreviews.swift` (developer tools
on the workbench model) and `LauncherUtilityPreviews.swift`; shared pieces
(`LauncherOutputText`, a read-only native NSTextView that holds the complete
result; `LauncherPreviewField`, a literal single-line native field;
`LauncherPreviewEditor`; `LauncherChoiceBar`; chip button styles) are in
`LauncherPreviewComponents.swift`. `LauncherModel.previewHeight(for:)`
reserves each command's height synchronously (the developer tools, QR and
Text Tools share one height; measured by
`LauncherInteractivePreviewTests.testEveryInteractivePreviewFitsItsReservedHeight`).
`LauncherPreview.make(text:command:context:)` still computes a bounded,
read-only summary off the main actor (header title/subtitle, notices,
accessibility for rows without a session); `LauncherModel.previews` caches
one per focused command, work for a row that lost focus is cancelled and
discarded, and a new selection clears the cache. Row headers and
`LauncherInteractivePreview.accessibilitySummary` always describe the live
session, never the original selection. Drafts that grow past 64 KB inside a
session (a pasted second text, a loaded snippet, or "Use as Input") show
`LauncherDraftLimitNotice` instead of editors
or a stale result; `UtilityWorkbenchModel.previewsOnly` (true for a row,
false while the tool is open) makes `schedule()` skip such drafts, so the
row never parses them and the full tool calculates them on open. A transferred
model stays in full-editor mode until its window closes; another open receives
a separate session, never the previous window's mutable draft.
The URL row edits the first 100 parameters (`LauncherURLParameterList.
compactLimit`, lazy rows, "Open for all" chip) while the model, the rebuilt
URL and Copy keep every parameter; the full workbench lists parameters in a
`LazyVStack`. Preview
inputs never claim focus when they mount (`focusesWhenAttached: false`);
while one is first responder, `LauncherWindowController` leaves Enter and the
arrows to it and Escape returns to search. A clicked read-only result is not
an input: arrows and Enter still navigate and open, Escape returns to search,
⌘C copies, and typing a character refocuses search before the key is
delivered. Tracked native menus (`isTrackingMenu`) and attached sheets own
the keyboard entirely and never dismiss the palette or open a tool. The
search field belongs only to the transient palette; opening a developer tool
closes search and opens a regular, independently resizable window. Sheets from
a preview (QR Save…) attach to the palette panel through `model.hostWindow` so it does
not dismiss. The QR row (`LauncherQRPreview`) shows a real code on a 128 pt
card rendered at two pixels per point; a code whose modules would get fewer
than two pixels on a standard display is "dense" and its Enlarge chip grows
the card (192–384 pt, two pixels per module) and the row through
`onPreviewResize`, once per real height change, also when the text's
density changes while enlarged; copies and saves use
`QRCodeGenerator.exportPixelSize` (≥ 512 px and four pixels per module).
`LauncherInteractivePreviewTests` decodes the compact card, the enlarged
card and the export with `CIDetector`. World Clock is interactive for every
selection: timestamp selections rank it first and seed the planner
(`expandsClock` reserves the height synchronously); other selections get a
live planner (`isFollowingNow`, refreshed by the row's timer). Enter always
hands over what the row shows: `WorldClockHandoff.followsNow` carries live
intent, so `WorldClockViewModel.adopt` returns an already open window to
now (dropping its seed and conversation) instead of keeping an older plan,
while a plain reopen without a handoff keeps whatever the window showed.
`LauncherModel` installs the `WorldClockViewModel` in `.preview` mode (no
preference writes, up to four zones: saved order, then local and UTC)
rendered by `LauncherClockPreviewView`. That row is not a button: the shared
`MeetingTimelineView` scrubber (AppKit drag + horizontal scroll wheel;
vertical scrolls pass through), day arrows, reference menu, and copilot own
their input, while Enter opens World Clock with a `WorldClockHandoff`
(previewed instant or live intent, chosen reference, and an in-memory
copilot snapshot) via `LauncherCommandContext`; `adopt` applies it without
saving preferences. Height changes from focus moves, the copilot transcript
and the QR card go through `onPreviewResize`, which never refocuses search
and fires once per real change; panel heights are clamped to the screen's
visible frame. SwiftUI's `ScrollView` is an `NSScrollView` that takes wheel
events before the hit-tested subview, so `TimelineScrubberView` claims
horizontal wheel events through a local monitor that exists only while it
is in a window and only for points inside its unclipped bounds (vertical
and outside events pass through; `BELLOBOX_E2E_WHEEL_DIAGNOSTICS=/path` logs
routing in DEBUG); nested native scroll views (result text, editors)
receive the wheel normally. `focusSearch` never steals focus from another
text input. `←/→` (⌥ hour, ⇧ day) nudge the preview only while the query is
empty and the clock row is focused. Ask AI's row never sends: Enter (Open)
carries the prompt draft unsent (`AIHandoff.run == false`, kept even without
a provider or selection); only Send, Return inside the prompt field, or a
quick action (which needs selected text) hands over `run == true`, and the
popup starts that one request through `ActionPopupViewModel.apply`. Keep
explicit query matches above suggestions and suggestions above
favorite/recent bonuses. Review fixtures (DEBUG):
`BELLOBOX_E2E_LAUNCHER_TEXT`/`_TEXT_FILE` open the palette with a selection,
`BELLOBOX_E2E_LAUNCHER_FOCUS=<command id>` highlights that row's interactive
preview without opening it, and `BELLOBOX_E2E_LAUNCHER_COMMAND` opens a tool.
`SettingsWindowController.show(settings:category:)` and
`MainWindowController.show(..., category:)` steer an open window through
`WindowNavigation`.

Normal launches and Dock/Finder reopens show `MainView`; only the shortcut and
explicit Search actions open the palette. `HomeCategory` organizes the tool
catalog and Home has ⌘1–⌘4 category shortcuts plus ⌘K search. Shared colors,
`ToolBadge`, `ShortcutBadge`, surfaces, and button styles live in `UI/Theme.swift`.
Use these tokens when adding or updating tools; honor Reduce Motion.
Home (`UI/MainView.swift`, pieces in `UI/HomeComponents.swift`) searches the tool
catalog inline: ⌘F focuses, Return opens the first match, Escape clears; ⌘K opens
the palette, which also finds apps. `HomeShelf` splits the overview into four
start tiles, favorites, up to three recents and the remaining everyday tools and
never lists a tool twice. The Developer page has sections per `DeveloperToolBrowser`
group. `LauncherStoredLists` is the only reader/writer of stored favorites/recents.
Settings and Setup use `settingsRows()`: `ToolSwitchRowStyle`, labelled content and
labelled `ToolMenuPicker`s put the name left and the control right. Menus use
`toolMenuStyle()` (quiet ink); orange text is for links, selection and emphasis.
`clearScrollerTrack()` hides the opaque legacy scroller track on glass.
`LauncherQuickAnswer` answers sums, percentages, unit conversions, colors and
10/13-digit Unix timestamps typed in the palette search, as the first result
(`LauncherResult.answer`). Return or a click copies it and closes the palette.
`LauncherDateAnswer` counts calendar days (in UTC, so clock changes never matter)
and `LauncherPlaceTimeAnswer` tells and converts times through the exact lookup
`WorldClockZoneCatalog.zone(named:)`; ambiguous abbreviations such as CST get no answer.
Parsing is strict: lone dates, versions, names and lone numbers must stay searches.
Tools are also found by a name typed without spaces ("worldclock").
Saved snippets are found by name in the palette (`LauncherResult.snippet`, two letters or more).
Return copies one that needs nothing; one with fields opens Snippets with the cursor in the first field.
Home and Settings share `SidebarItemStyle` (34 pt rows, tinted selection) and a
200 pt sidebar. `ToolSectionHeading` provides the common section hierarchy. Quiet dividers use `BoxTheme.separator`;
selected tabs use a raised surface and orange ink, reserving filled orange for
primary actions. World Clock icon controls reuse `ToolIconButtonStyle` at their
existing reserved sizes. Ask AI measures a bounded prefix for selection-preview
height (32–120 pt), so short text leaves room for the prompt and writing actions;
the complete selection remains scrollable. Provider model-load errors take
their own layout space instead of overlapping the next field.
Surfaces are neutral gray in light mode and graphite in dark mode, flat and without
shadows. Tool badges use one color per `ToolFamily` (`BoxTheme.tint(for:)`); every
command needs a family, and commands sharing a symbol must agree. Semantic status
colors stay distinct. `ToolChoiceBar`
serves compact previews and full tool tabs, `ToolTextFieldStyle` styles native
fields, and `ToolLinkButtonStyle` prevents macOS link buttons from reverting to
blue. Native controls also inherit `accentColor(accentFill)`. Text actions use
shared primary/secondary styles, square actions use 28 pt `ToolIconButtonStyle`,
and hover feedback respects Reduce Motion. Screenshot hosts own toolbar padding
once (44 pt overlay); popup toolbars and footers rearrange below 760 pt and remain
usable at 640 × 440, keeping the canvas and export actions on screen.
`AppBrandIcon` uses the shipped app artwork in Home, Settings, and Setup. Main,
World Clock, Settings, and Setup share `AppWindowChrome` and standard-sized native window controls;
World Clock remains floating across Spaces without the smaller utility style.
Ask AI centers in the selection's display (the pointer's display without a
selection), fits its visible frame, and scrolls its content on smaller screens.
It opens at `ActionPopupView.idleSize` and grows to `preferredSize` on the first run.
Other unanchored tool popups center too; recording HUDs keep pointer-relative
placement. `ScreenPlacement.popupFrame` fits both size and position.
`ToolViewport` preserves usable layout dimensions and enables scrolling only
on overflowing axes, and a scroll bar on one axis never calls up the other (the tool gets that much
narrower, so a hosted view must not repeat its minimum size in a frame); adaptive AI, QR, text and screenshot views absorb height
changes. Workspace controllers fit their full native frame (title bar included)
and recover off-screen windows on reopen. Popup minimize/restore retains the
first responder and honors Reduce Motion. `PopupChromeButton` is shared by
full and minimized headers. QR and developer editors focus their first input.
Searching from a workbench opens a new palette without closing the tool; its
pending focus request survives until the native search field is ready.
`LiteralTextEditor` uses a plain native NSTextView for utility, QR and text
inputs: smart quotes, dashes, text replacement and spell correction are off;
local typing keeps native undo, selection and input-method composition.
DEBUG `BELLOBOX_E2E_POPUP_VIEWPORT=width,height` reviews constrained tool panels;
`BELLOBOX_E2E_TEXT_TOOLS_TEXT` opens an isolated text editor fixture.
The palette follows the orange toolbox icon: `BoxTheme.accent` is adaptive
text/icon ink (burnt orange in light, peach in dark); use
`accentFill` behind white labels; `BoxTheme.brand` is the
icon's own orange for decorative washes and badges only, never text. Use the
semantic success/warning/danger colors for status text (warning stays golden so
it is never mistaken for the accent). `ThemeContrastTests` verifies small-text
contrast and the warm hues in both appearances.
World Clock uses the native search field for focused, keyboard-navigable location
search (⌘L). `WorldClockCopilotSession` (in `WorldClock/WorldClockCopilot.swift`)
is the ephemeral copilot shared by the window (⌘J) and the palette preview:
explicit Send only, run-ID guard against stale replies, cancel/retry, and a
missing-provider state. `WorldClockAIResolver` builds the planner-context prompt
and parses the JSON envelope; suggestions become a `WorldClockCopilotPlan` that
is validated against the current planner and applied only on the user's Apply
(the preview applies time only and shows location parts as "press Enter to
apply"; the window may add/replace locations and saves). Completion is tracked
per part (`WorldClockCopilotPlan.Parts`), so a mixed suggestion whose time was
applied in the palette still offers its locations in the window. Questions are bounded
by characters and UTF-8 bytes; a rejected question keeps the draft and clears
retry intent. Suggested instants must fall within Gregorian years 1–9999.
Never log prompts or replies. Review fixtures (DEBUG only): `BELLOBOX_E2E_WORLD_CLOCK_ZONES`
seeds isolated locations for both the window and the palette, and
`BELLOBOX_E2E_WORLD_CLOCK_COPILOT=scripted|error|slow` swaps in an offline
responder; neither enables a real provider.

Full developer tools live in `Launcher/UtilityWorkbenchWindowController.swift`.
Their result fills the height that is left, and `UtilityWorkbenchView.lastResult`
stays on screen while the next one is worked out (Copy and Replace still wait).
`UnitTool.reading` accepts a written unit ("5 km"); it sets the From menu until the
user picks another. Throw `UtilityError(incomplete:)` when only another part, such as
a key, is missing: it reads as guidance, never as a red error. Use `counted(_:_:)`
for every count in user text. Editing `urlDraft` rebuilds the URL at once; there is no Build button, and
`URLInspection.isTracking` lists what Remove Tracking drops. `RegexTester.commonPatterns` feeds the Patterns menu.
Add tests inside a test class, not before a file's last brace: helper classes at the end never run.
Compare lives in `TextComparison.swift` (rows, folding, patch) and `ComparisonRowsView`; up to 8,000 lines its rows are pinned by
`ComparisonCorpusTests`. `JSONPathTool` reads JSONPath, jq paths and pointers. XML, plist, header and cookie results are plain by default and
keep their exact form as a second choice (Ordered tree, Typed, JSON); `HTTPFieldNotes` explains values and must stay silent when unsure.
`DeveloperJSON.reformatted` only moves spaces: ask `DeveloperJSON.parse` first, always. Text people paste can be one huge line, so recognize it by walking it once:
no pattern with a repeat inside a repeat, and nothing that reads to the end again from every place. A correction that would lose a value is no correction.
⌘Return in the palette is `LauncherModel.pasteAction`: it replaces the selection, or inserts at the cursor of `insertionTarget`, the app the palette
was opened over. An answer in Ask AI offers Text / Formatted when `MarkdownTool.isFormatted`; Copy and Replace always use the text.
Home and Settings work down to 700 × 520, World Clock to 640 × 500, so they fit half a laptop screen; check new pages at that size.
`DeveloperJSON.reformatted` keeps key order, numbers and escapes; JSON Tools sorts only on request. Parser errors
give line, column, a hint and an excerpt with ▸ at the spot. `HTTPInspectionResult` is shown and copied one half at a
time (`responsePart`); `HTTPRequestDraft.curlCommand()` must import back as the same draft.
`CronSchedule.summary` is nil unless a short sentence is exact.
`UtilityWorkbenchWindows` owns independent windows outside palette lifetime.
All 51 developer tools stay open across outside clicks, focus changes and later
shortcuts, with standard close/minimize controls and native glass styling.
“New Window” / ⌘N opens a fresh instance of the same tool, ⌘K opens search, and
⌘W closes only the key tool. Escape leaves the tool open. Keyboard equivalents
belong to the key window, not one global SwiftUI shortcut per instance; sheets
and input-method composition keep their keys. Opening Home's tool shortcuts
skips the transient panel entirely. Search requests from an open tool go through
the overlay's capture guards. Closing a tool cancels only its own work and
releases that window; ordinary palette cleanup never cancels transferred work.
Pin callbacks survive the handoff; drafts and request data stay in memory only.

It follows the same packaging conventions as the sibling Bello macOS apps
(BelloGesture, BelloWall, BelloTracker): xcodegen project, Developer-ID signed
DMG, Sparkle appcast, published to belloware.com.

Native frosted window backgrounds live in `UI/WindowMaterials.swift`. Settings →
General → Appearance independently selects System/Light/Dark and Glass/Solid.
Glass is the default; Reduce Transparency or Increase Contrast uses the solid
fallback without rewriting that choice. Each hosting-window root injects its
own `windowSurfacePreferences(settings)` scope, which must not reset the
ancestor's `hasWindowMaterial` marker. `workspaceBackground` owns one full-alpha
`.hudWindow` `NSVisualEffectView`; workspace controllers put it outside
`ToolViewport` so the title bar and scrolling edges share the same backdrop.
`AppWindowChrome` uses full-size content with standard controls; its `size`
helper preserves the requested usable height below the native title bar.
Nested popup cards inherit the backdrop; a separate SwiftUI sheet requests
`newWindow: true`. Sidebars and footers use lightweight `ChromeSurface`.
Cards, controls, editors and results use `ToolSurface`/`toolSurface` with
translucent backing in Glass, opaque backing in Solid/accessibility fallback,
and full-opacity foreground. QR modules/quiet zones, screenshot pixels, media,
and visual-tool samples keep their original colors. `ToolMenuPicker` provides
native selection menus with shared control backing and a single current-value
Text label. Opaque `primaryText`/`secondaryText` ink avoids fading descriptions
into the desktop. The effect cannot hit-test or become first responder, and
preference changes keep the content tree mounted (native selection and undo
survive). Never lower the effect's alpha, add per-row materials, blur timers or
custom snapshot loops. This uses macOS 13-compatible materials, not the macOS
26-only Liquid Glass API. `WindowMaterialTests` checks persistence, accessibility
fallback, effect reuse, title-bar coverage, usable height, foreground opacity,
native menus and native editing across live changes.

## Project Structure

```
BelloBox/
├── project.yml                     # xcodegen project definition (source of truth)
├── BelloBox.xcodeproj              # generated by `xcodegen generate` (committed)
├── BelloBox/
│   ├── BelloBoxApp.swift           # @main App, MenuBarExtra, Sparkle updater, AppDelegate
│   ├── Info.plist                  # regular app + Sparkle SUFeedURL/SUPublicEDKey
│   ├── BelloBox.{Debug,Release}.entitlements   # sandbox disabled (needs Accessibility)
│   ├── Assets.xcassets/AppIcon.appiconset      # generated by scripts/generate-app-icons.swift
│   ├── AI/                         # Provider-agnostic AI layer
│   │   ├── AIConfig.swift          # ProviderKind, AIConfig, AIError
│   │   ├── AIClient.swift          # request building + SSE streaming (OpenAI + Anthropic)
│   │   ├── CodexAppServerClient.swift # local Codex app-server transport
│   │   └── QuickAction.swift       # one-click transformations + prompt builder
│   ├── Recording/                  # Screen recording, audio, overlays, privacy, GIF/ (transcoder, synthetic fixtures)
│   ├── WorldClock/                 # Timeline/zone models, planner view model, copilot session + resolver
│   ├── Launcher/                   # Search palette, command catalog, shared workbench, clock preview
│   ├── DeveloperTools/             # Offline engines, snippet store, explicit HTTP client
│   ├── ThirdPartyNotices.txt       # Yams and LibYAML licenses (bundled resource)
│   ├── Screenshot/                 # Screenshot domain; keep separate from TextSelection
│   │   ├── ScreenshotModels.swift  # capture/document/scrolling models
│   │   ├── AnnotationModel.swift   # annotation value models
│   │   ├── ScreenCaptureService.swift       # ScreenCaptureKit capture
│   │   ├── RegionCaptureOverlayController.swift
│   │   ├── WindowCapturePicker.swift
│   │   ├── ScrollCaptureCoordinator.swift
│   │   ├── ImageStitcher.swift
│   │   ├── AnnotationRenderer.swift
│   │   ├── ImageExportService.swift
│   │   └── OCR/                    # Apple Vision + optional LLM OCR
│   │       ├── MacVisionOCRService.swift
│   │       ├── LLMOCRService.swift
│   │       └── AIImageClient.swift # multimodal request builders only
│   ├── Tools/
│   │   ├── QRCodeGenerator.swift   # CoreImage QR rendering (NSImage / PNG)
│   │   ├── TextTransforms.swift    # case / encode / decode / hash / lines / pretty-print
│   │   ├── TokenEstimator.swift    # model-aware token estimate (heuristic)
│   │   └── CodexCLI.swift          # locate the codex binary + preset models
│   ├── Settings/
│   │   ├── AppSettings.swift       # UserDefaults-backed config (ObservableObject)
│   │   └── KeychainStore.swift     # API keys stored in the Keychain
│   ├── Selection/
│   │   ├── AccessibilityService.swift   # AX read selection + bounds, ⌘C/⌘V helpers
│   │   └── SelectionMonitor.swift       # global mouse-up + hotkey monitors
│   └── UI/
│       ├── SelectionOverlayController.swift  # orchestrates monitor → toolbar → AI/QR popup; restarts monitors on grant
│       │                                     #   (+Screenshots, +Recording; DEBUG fixtures in ReviewFixtures/)
│       ├── CaptureOverlayController.swift    # capture overlay session; CaptureOverlayView = events, CaptureOverlaySurfaces = SwiftUI
│       ├── PinnedScreenshots.swift           # screenshots kept in front of other windows
│       ├── FileDragHandle.swift              # drags a file out; DraggedFiles lives until quit
│       ├── FloatingPanel.swift               # non-activating NSPanel subclasses + placement
│       ├── FloatingButtonView.swift          # floating toolbar (AI, screenshot, recording, QR, text tools)
│       ├── ActionPopupView.swift             # the AI popup (SwiftUI)
│       ├── ActionPopupViewModel.swift        # runs AI actions, streams result
│       ├── QRCodePopupView.swift             # the QR popup + view model (editable text, copy/save)
│       ├── TextToolsPopupView.swift          # the text-tools popup + view model (inline token-model picker)
│       ├── ScreenshotCaptureChooserView.swift
│       ├── ScreenshotPopupView.swift          # annotation/OCR editor (model in ScreenshotPopupViewModel.swift)
│       ├── AnnotationCanvasView.swift
│       ├── OCRPanelView.swift
│       ├── OCRTextRegionsOverlayView.swift
│       ├── ScrollCaptureHUDView.swift
│       ├── RecordingOptionsBar.swift / RecordingHUDView.swift / RecordingReviewView.swift
│       ├── GIFExportViews.swift              # GIF export panel, Video to GIF popup, animated GIF preview
│       ├── Theme.swift                       # design system: orange brand tokens, PopupHeader, popupCard, button styles, appear animation
│       ├── WorldClockView.swift              # dedicated World Clock window (planner, locations, copilot)
│       ├── WorldClockComponents.swift        # shared timeline scrubber, quality badge, icon buttons
│       ├── WorldClockCopilotView.swift       # copilot transcript/input, planner + compact styles
│       ├── MainView.swift                    # the home window (status, how-to, Settings / Updates)
│       ├── MainWindowController.swift         # hosts the home window (centered)
│       ├── ProviderConfigView.swift          # shared provider setup (3 providers, model load, say-hi test)
│       ├── OnboardingView.swift              # first-run flow (welcome → permission → provider → done); Skip allowed
│       ├── OnboardingWindowController.swift  # hosts onboarding in a window
│       └── SettingsView.swift                # provider/endpoint/key/model/prompt UI
├── BelloBoxTests/                  # unit tests (request building + SSE parsing)
└── scripts/
    ├── sparkle-release.sh          # build, sign, notarize, DMG, appcast
    ├── generate-dmg-background.swift
    ├── write-dmg-dsstore.py
    ├── generate-app-icons.swift
    └── run-tests.sh
```

## Reading what people paste, and the palette's own answers

- JSON goes through `JSONRepair` when strict parsing fails (comments, trailing commas, single quotes, Python literals);
  the result carries a `WorkbenchResult.notice` saying what was changed. Text that is only unfinished ("{name") is not
  repaired. `JSONObject` keeps key order everywhere; never go through a plain Dictionary.
- `CurlImporter`, `CronSchedule` (crontab lines, Quartz, AWS, seconds first) and `DeveloperTime` say in a note how
  they read an unusual form. Never guess silently.
- `LauncherSearch.swift` ranks tools: title, then `aliases`, then description; the typo pass runs only when nothing else
  matches. Add everyday words for a new tool to `aliases`, not to the title.
- `LauncherTextAction.swift` runs Text Tools transforms and generators from the search field ("base64 hello", "uuid 5").
  Return copies, ⌘Return replaces the selection. Generated values are kept per query, so drawing the row again never
  changes what Return copies. Nothing is recorded or stored.
- Pasting a paragraph, JSON or a token into the empty search field makes it the input (`LauncherSelectionContext.readsAsInput`).
- `JWTSignature` checks tokens locally with a typed secret, PEM, certificate or JWK. An HS token is never checked with a
  public key, `alg: none` is never valid, and `prepareToKeep` drops the key like the HMAC one.
- `MarkdownTool` walks the system's `AttributedString(markdown:)` with full syntax. Raw HTML stays text, links keep only
  web, mail and relative addresses, images are never loaded.
- `JSONCodeTool` names nested types after their field; check changes with the real compilers (swiftc, python3, node, rustfmt).
- Developer windows from 960 pt wide put the result beside the input with one `AnyLayout`, so editors keep focus and undo.
- Test and review runs never start Sparkle (`AppDelegate.mayCheckForUpdates`), and `TestEnvironment` leaves a small helper
  behind for some seconds that removes the settings files macOS writes after the test process has ended.

## Keyboard behaviour every tool shares

- **Undo.** A change a button makes (Clear, Paste, Example, Use as Input, Load Snippet, Remove
  Tracking…) goes through `UtilityWorkbenchModel.edit(_:_:)` (`Launcher/UtilityWorkbenchDraft.swift`)
  or `AppSettings.replace(_:with:name:undo:)`, so one ⌘Z restores the whole draft. New draft state
  belongs in `UtilityWorkbenchDraft`. `LiteralTextEditor` records app-made replacements itself.
  World Clock records locations, reference, Now and copilot plans (`WorldClockViewModel.undoManager`).
- **Fields.** Use `ToolField` (`UI/ToolField.swift`), not SwiftUI `TextField`, for anything a tool or
  Settings edits: SwiftUI's keeps a separate history and swaps in smart quotes. `FieldUndoManager`
  tries the field's typing first, then the window's history; `commitTyping` turns typing into a window
  step when the field is left or before a button changes something. `takesFocus` is for a field the
  user just asked for (Add Parameter). Without `onSubmit`, Return presses the window's default button; without `onEscape`,
  Escape goes to the window, so a popup still closes. Multi-line prompts use `PromptField` (Return sends, ⇧Return
  adds a line). Tab types a tab in developer tools and Text Tools, and moves on in prompts and QR codes (`tabMovesFocus`).
- **Find.** `UI/TextFind.swift` routes ⌘F, ⌘G, ⇧⌘G and the Edit menu to the long result of the key
  window. Show long read-only text with `LauncherOutputText`.
- **Close and reopen.** ⌘W, ⌘M and Escape act on popups like their header buttons (`PopupPanel`
  callbacks). Closed work goes to `ClosedTools` (memory only, last five, never an HMAC key;
  requests, tokens and screenshots only for ten minutes; windows are not restorable, so AppKit saves none of it either) and comes
  back with ⇧⌘T, the File menu, the menu bar and the palette footer. Give a new popup a `reopen`
  closure when closing it could lose something; return nil when there is nothing to lose.
  An annotated screenshot stays reopenable for ten minutes, also after Copy & Finish and from the
  capture overlay (`CaptureOverlayController.onDrawingClosed`). World Clock keeps a picked time and
  the copilot conversation. Home comes back when a capture started there ends before anything was
  picked (`captureFromWindow`).
- **Escape** ends the innermost thing: a running AI answer, then the popup; a screenshot label keeps
  its words. Return and ⌘Z belong to the label while it is being typed.
- ⌘C with no text selected copies the screenshot or movie (`CopyingPanel.onCopy`). Space plays and
  pauses a movie. Settings pages are ⌘1–⌘8. In Home, typing anywhere searches and arrows move through
  the results. Tab in the palette enters the preview's first field, Escape returns to search.
- Live Transcribe: ⌘Return starts (never plain Return: a held key must not open the microphone),
  ⌘P pauses, ⌘. stops, ⌘F finds in the transcript (`TranscriptFind`).
- **Ask AI.** A sent instruction stays in the field, selected: typing starts the next one, an arrow key
  edits it. Return while an answer is being written sends nothing and changes nothing.
  Use as Input makes the next action work on the answer (`answerInUse`/`sourceText`); Run Again repeats
  on the text it first used, and Replace always replaces the original selection,
  keeping the spaces and line breaks around it (`TextSelection.fitted`, also for formatted JSON and Pretty).
- **Replace.** ⌘Return replaces the original selection from Ask AI, Text Tools and the developer tools
  (in HTTP it sends). A button with a shortcut must read its model when pressed, never a value captured
  while drawing: SwiftUI can keep the first action after the view has changed.
- **Drawings.** With Select, a click picks the topmost drawing (`selectedAnnotationID`): dragging or
  the arrow keys (⇧ for ten pixels) move it, Delete removes it, Escape lets go of it before it closes
  anything. A drag, or presses in a row, are one undo step. Keys arrive through
  `CopyingPanel.onEditKey`, after every field and control. In the capture overlay only a press that
  misses every drawing moves the selection.
  The style controls edit `currentStyle` through `restyle(_:_:)`: the picked drawing, the next one and
  the remembered style (`AnnotationMemory`, one key, colours and sizes only) change together. What was
  just drawn stays marked, so its grab points (`AnnotationResize`) and controls work at once. Sizes are
  chosen in points and drawn in pixels (`pointScale`); never compare them across displays without it.
  A step's number is its place among the steps, never stored. Letters pick tools (`AnnotationTool.letter`);
  a new tool needs a free letter and digit, and the old digits stay where they are.
- **Picking an area.** `CaptureDrag` holds the rules for Space, ⇧ and ⌥; Return picks `LastCaptureArea`
  (a rectangle and a display, nothing else). `CaptureSnapping` pulls a corner onto a visible window edge; ⌘ turns it off. With nothing picked in the editor, the arrows move the area.
  The magnifier shows the frozen snapshot, so it does not exist while recording is being set up.
- **Number keys.** ⌘1–⌘9 pick a mode (`ToolChoiceBar(numberedShortcuts:)`) or an AI action
  (`ToolNumberShortcut`); ⌘R retries an answer or generates again. Name a new shortcut in the
  control's `help`, and check it is free in that window.
- **Panels inside a window** (GIF options, the upload check) use `overlayCard()`: glass is behind the
  whole window, so a plain `popupCard()` over a movie or screenshot is see-through.

`KeyboardFlowTests` covers these through the native views. An AI request is sent even without an API key, so
tests and reviews must point the provider at a loopback address.

## Conventions

- AI generation preferences live in `AIGenerationOptions.swift` and the bounded
  `AppSettings.modelGeneration` store, keyed by a hash of provider/endpoint/model.
  New models omit temperature, effort and thinking overrides; explicit changes
  persist only numeric/enum options, never prompts or credentials. Legacy global
  temperature migrates once to the selected HTTP model; Codex effort migrates to
  its configured model. Reset cannot reimport a legacy value. Use
  `AIConfig.applyGenerationOptions(to:format:)` for all text and image builders:
  Chat uses `reasoning_effort`, Responses `reasoning.effort`, Anthropic
  `output_config.effort`. Anthropic adaptive/budgeted thinking omits temperature;
  budgeted thinking reserves 2,048 output tokens beyond its bounded budget.
  Reasoning-only token exhaustion produces actionable settings guidance, and
  thinking blocks never appear in user output. `AIGenerationSettingsView` is
  shared by Settings and Setup; editing never sends. A config change clears a
  previous connection-test result, and late replies cannot validate newer options.

- `AIError` explains a failed request by its status and quotes the provider after it;
  `needsSettings` decides whether the popup offers Settings, which opens the AI page and
  minimizes the popup so Retry still works. Text that arrived before an error stays visible.
- Bundle id: `com.ainoob.BelloBox`; Team: `43TXHV3TM3`.
- Regular app with a menu-bar extra and Dock presence for app windows. Not
  sandboxed — it reads the selection from other apps over the Accessibility API
  and pastes replacements.
- Keep developer utilities local, except explicit HTTP Send. cURL import never
  executes a shell or reads referenced files. Do not persist HTTP/JWT input or
  response history. HTTP redirects remain visible rather than auto-followed.
  YAML uses pinned Yams; retain third-party notices when updating it.
- Screenshot capture requires Screen Recording permission and uses
  ScreenCaptureKit as the primary path. Local annotation, stitching, and Mac OCR
  stay on-device.
- Save/open panels and destructive confirmations use `WindowDialogPresenter`
  with the invoking view's weak `hostWindow` (`DialogWindowReader`). They attach
  as sheets and sit above all visible BelloBox windows. Keep capture shields at
  `.screenSaver`: lowering them would expose other apps and change capture/focus
  behavior. Only the dialog level changes, restored before completion on both
  acceptance and cancellation, including when an export subsequently fails.
  New screenshot/recording requests stop while any dialog or native/SwiftUI sheet
  is open, with a brief non-interactive tooltip. Recheck before creating capture
  shields after asynchronous snapshot preparation. Dialog state belongs to each
  owner: capture Escape monitors defer to their own sheets and leave other
  windows' key events alone; closing an overlay cancels only its pending sheet.
  This policy covers PNG, OCR, QR, movie/GIF, diagnostics, and
  screenshot/recording/snippet discard confirmations. LLM OCR approval and GIF
  options remain inside the editor's own surface.
- Exports: `ImageExportService.copyToPasteboard` returns at once; `PNGEncoding` encodes once off the main
  thread and the clipboard asks for it (TIFF only on demand). Never build an `NSImage` or a TIFF for a copy.
  Pass the document's scale so the file carries its resolution. Files are named by `ImageExportService.stamp`.
- Trimming: `RecordingReviewViewModel.recordingURL` is never changed; `fileURL` is what is on show. A cut
  beginning must be re-encoded (`RecordingTrimmer.preset`): passthrough keeps the hidden pictures in the file.
- `drag?.change(to: point(for: event))` crashes when `point(for:)` reads `drag`: optional chaining
  opens the property first. Work the argument out in its own line. Unit tests of the struct can't see
  it; `testDraggingWithEveryKeyThroughTheOverlay` sends real events through the view.
- `RecordingEngine.cancel()` deletes the movie: only the person may cause it once filming has begun.
  Whatever else ends a recording goes through `RecordingCoordinator.stop(after:)`, which keeps it.
  Capture files are written in fragments; `RecordingRecovery` offers one left by a crash at the next
  start (try it with `BELLOBOX_RECORDINGS_DIR=<folder>`, DEBUG, never the real folder).
- Quitting goes through `SelectionOverlayController.mayQuit`. A new tool that holds work which only
  exists in the app adds itself to `UnfinishedWork`.
- Stitched captures keep the frames' own color space, and `ImageStitcher.GrayCache` lives for one
  join only. `BELLOBOX_E2E_TRANSCRIBE=1|fast` and `BELLOBOX_E2E_DICTATION=hold|fail` show Live
  Transcribe and Hold to Talk with scripted speech, no microphone and no network.
- Annotations: `ScreenshotAnnotation.erasures` are per-annotation brush strokes
  in document pixels; `AnnotationRenderer` draws an erased annotation into a
  transparency layer clipped to `paintedRect(for:)` and punches the strokes out
  with destination-out, so the screenshot pixels, other annotations and later
  annotations are never affected. Erasures move with text labels and shift with
  crops (`ScreenshotAnnotation.offset`). One eraser drag = one undo step
  (`beginErasing`/`erase(toVisiblePoint:)`/`endErasing`, the mouse-up point
  included); nothing is ever deleted on the eraser's behalf, so paint outside
  the brush (thick-stroke edges, arrowheads, unbrushed mask) always survives.
  Masks (`AnnotationKind.blur`) keep `AnnotationStyle.maskFill` opaque whatever
  the picker sends; `MaskPattern` ink sits over the fill. Live canvas, export
  and OCR share `drawAnnotations`. `@Published` observers on the editor view
  model re-enter on every write: normalize with a guarded write-back, never an
  unconditional one (that recursion crashed the editor).
- The popup editor draws the base image through `ScreenshotBaseImageNSView`
  (`draw(_:)`, downsampled display copies), never as one layer texture: tall
  scrolling captures exceed GPU texture limits. `ZoomableCanvasScrollView`
  (an `NSScrollView`) applies `CanvasZoom` literally: Fit/Fit Width use the real
  clip size with legacy scrollers deducted, magnifications pass an explicit
  `renderScale` into `AnnotationCanvasView`/`ImageViewport(scale:)`, centring
  padding never changes magnification, and the laid-out scale is published as
  `displayedScale`. `ScreenshotDocument.captureNotes` carry stitch warnings
  into the editor banner (`CaptureNotesBanner`: two inline, "Show all" for the
  rest; the engine puts incomplete-capture notes first).
- Scrolling capture: the toolbar action is "Scrolling Capture"; the HUD shows
  the mode (manual vs auto-scroll), screens/pixels captured, frames against the
  limit, and messages such as a scroll jump without overlap. Review fixture
  `BELLOBOX_E2E_SCROLL_HUD_DEMO=full|compact` (DEBUG) samples a real scrollable
  window by rendering it, so the HUD, auto-scroll, Finish and Cancel work
  without Screen Recording.
- Recording GIF mode records the movie first; `RecordingCoordinator` converts
  it after `stop()` (`.convertingToGIF(progress:)`, cancel keeps the movie and
  reviews it with a note) and reviews `.reviewing(movie, gif:)`. `GIFTranscoder`
  decodes with `AVAssetReader`, orients frames with the preferred transform,
  writes through ImageIO to a staged sibling, validates the file reads back as
  a GIF with the planned frame count, then renames atomically; cancellation or
  failure removes the staged file and never touches the source. Options are
  bounded (`GIFExportOptions`: ≤120 s, ≤3000 frames, ≤1080 px, 5–20 fps). The
  standalone converter only takes files from the open panel. Timing: frame
  delays are a centisecond budget of the clip length (7, 6, 7… at 15 fps, the
  partial last frame included, none below 2 cs), so intended and encoded length
  differ by at most a centisecond. Repeat semantics follow browsers: a NETSCAPE
  block with 0 repeats forever, N means N extra plays, none means once. One-shot
  GIFs omit the loop property; `GIFLoopBlock.strip` can remove an unexpected
  repeat block structurally, and `validate` checks both modes. `AnimatedGIFNSView`
  applies the same rule, starts paused under Reduce Motion, and reloads on a
  `revision` change. The source can never be the destination (`isSameFile`
  resolves symlinks and file identity). Every job in the review and converter
  view models is generation-guarded; closing cancels it. DEBUG fixtures:
  `BELLOBOX_E2E_RECORDING_OPTIONS=1|gif`, `BELLOBOX_E2E_RECORDING_HUD=
  recording|paused|gif|hidden`, `BELLOBOX_E2E_CONVERTING_GIF=<progress>`,
  `BELLOBOX_E2E_RECORDING_REVIEW_FILE=<mov>` (+`_GIF`), `BELLOBOX_E2E_VIDEO_TO_
  GIF=1|<mov>`, and `BELLOBOX_E2E_WRITE_SYNTHETIC_ASSETS=<dir>` writes
  `tall-page.png`, `screenshot.png`, `sample.mov`, `sample-portrait.mov`
  (`SyntheticMediaFixture`) for those fixtures and for tests. Launch fixtures
  with `-hasCompletedSetup YES -floatingButtonEnabled NO -appearance light`
  process arguments and `BELLOBOX_DISABLE_KEYCHAIN=1`; never override `HOME` or
  `defaults write` the real bundle.
- LLM OCR is the only approved screenshot-to-provider path. It must require
  explicit user confirmation and upload the crop/redaction-aware OCR image, not
  the raw screenshot. Do not log screenshots, Base64 image payloads, provider
  OCR responses, or copied OCR text.
- Do not thread screenshot/image state through `TextSelection`, QR, Text Tools,
  or the text-only AI action models. Keep image logic in `BelloBox/Screenshot`
  and `BelloBox/Screenshot/OCR`.
- Sparkle: shared EdDSA public key `slSJ7z2j8RDa266+E/7To5AOOloc2YtiMUZUVEIhwNA=`
  (private key lives in the login keychain, `acct=ed25519`,
  `svce=https://sparkle-project.org`). Feed: `https://belloware.com/assets/bello_box.appcast.xml`.
- First launch shows `OnboardingView`; it is reopenable from the menu bar
  ("Set Up Bello Box…").
- Gotcha: a global keyboard monitor only receives events once the process is
  Accessibility-trusted. `SelectionOverlayController` watches the trust state and
  calls `restartMonitors()` when access is granted while running, so the ⌃⌥⌘B
  hotkey works without relaunching.

## Building

```bash
xcodegen generate                  # regenerate BelloBox.xcodeproj from project.yml
xcodebuild build -project BelloBox.xcodeproj -scheme BelloBox -configuration Debug -destination 'platform=macOS'
```

Tests:

```bash
./scripts/run-tests.sh
```

When splitting the suites over parallel processes, run `DialogPresentationTests`,
`AdditionalUtilityTests` and `RecordingEngineE2ETests` alone afterwards: they need
native save panels and real-time recording. `BelloBoxTests/TestEnvironment.swift` (the test bundle's
principal class) swaps the general clipboard for a private one, so no test can touch the person's.
It also deletes most settings files of the suites a test removed, so every suite needs a
`removePersistentDomain`; `throwawayDefaults(_:)` does that by itself.

## Release Process

1. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, then
   `xcodegen generate`.
2. Commit and push BelloBox to its upstream before publishing artifacts.
3. Smoke package without notarization: `NOTARIZE=0 ./scripts/sparkle-release.sh`.
4. Real release: `./scripts/sparkle-release.sh`
   (reads the Sparkle EdDSA secret from the login keychain; produces
   `dist/updates/BelloBox-<version>.dmg` and `dist/updates/bello_box.appcast.xml`).
5. Verify: `spctl -a -t open --context context:primary-signature -v dist/updates/BelloBox-<version>.dmg`.
6. Publish to the website:
   ```bash
   ditto dist/updates/BelloBox-<version>.dmg ../belloware.com/assets/BelloBox-<version>.dmg
   cp dist/updates/bello_box.appcast.xml ../belloware.com/assets/bello_box.appcast.xml
   ```
7. Update `../belloware.com/bello-box.html`. The page is intentionally **unlisted**:
   do NOT add it to `index.html` or `sitemap.xml` while the app is unpublished.
8. Commit and push `belloware.com`.
