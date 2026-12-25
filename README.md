# Bello Box

A macOS command palette for everyday utilities and developer tools.

Select text in **any** app — a note, an email, a code comment, a web form — and a
small Bello Box toolbar appears next to your selection. Press **⌃⌥⌘B** to open
the searchable command palette, with or without a selection. Relevant tools are
suggested from the selected text; use **Use Clipboard** to bring in clipboard
text explicitly. Search by name or keyword, navigate with **↑/↓**, and press
**Return** to open a tool. Star favorites, use **⌘K** to return to all commands,
or **Esc** to go back and close. The compact palette focuses search immediately
and dismisses when you click elsewhere. Drafts survive tool switching until the
palette is closed; recent commands remember tool names only.

Type what you want done, not only a tool's name: **base64**, **md5**, **snake case**
or **sort lines** work on the selected text, and **base64 hello** on the text you
type. **uuid 5**, **password 24**, **lorem** or **now** make a new value, and **0xff**
or **255 in hex** convert a number. **Return** copies the result. **⌘Return**
replaces the selection, or inserts the result at the cursor when nothing is selected. A misspelled name still finds its tool, and pasting a
document into the empty search uses it as the input.

Tool suggestions learn from what you open for similar text. Repeated choices
can become the default for JSON, timestamps, links, and other text categories;
explicit searches still take priority. Older preferences gradually fade.
Learning stores only tool/category IDs, bounded weights, and usage times on
this Mac. Reset it from **Settings → General → Tool Suggestions**.

With selected text, the best match is selected automatically and expands into
a preview: JSON and tabular data show a formatted excerpt, URLs and cURL show
their structure, JWTs show decoded content with an unverified-signature
warning, cron shows upcoming runs, and plain text shows counts. Press
**Return** to open the full tool. **↑/↓** expand the focused command and collapse
the previous row, including when searching. Preview generation runs locally
in the background and never sends requests or changes the selected text.
Window and selection transitions honor macOS **Reduce Motion**.

A selected timestamp initially suggests a working World Clock planner: drag the
timeline, scroll sideways over it for 15-minute steps, use **←/→** while the
search field is empty (**⌥** for an hour, **⇧** for a day), or step days with
the arrows, and up to four locations update together with day-change badges.
**Selected time** returns to the timestamp you selected, and **Return** opens
the full World Clock at the time and reference you are previewing, carrying
the copilot conversation along in memory. The preview never changes your saved
locations; a suggested location shows "press Return to apply" and becomes
applicable in the full window. Its copilot field asks your configured AI
provider about the previewed time only when you press **Send**.

Opening Bello Box from the Dock or Finder brings up **Home**, a workspace with
Overview, Developer, Capture, and Text & AI categories. Use **⌘1–⌘4** to switch
categories, type in the search field (**⌘F**) to filter tools as you go, and press
**⌘K** to open the palette, which also finds apps. Favorites, recent tools and the
everyday tools share one overview. The global shortcut opens the compact palette
from other apps, and typing `12*8.5`, `5 km to mi`, `#ff6600` or a Unix timestamp
there answers right away. Surfaces are neutral in both themes; each group of tools
has its own icon color, and orange marks selection and main actions. Choose **System**, **Light**, or
**Dark** in Settings → General. Theme previews show each option, and changes
apply to windows that are already open. Shared accent and status text colors
are checked for contrast on both themes.
Home, Settings, and the setup guide use the actual orange toolbox icon and
shared controls. Workspace windows open centered on the invocation display;
tools opened without a selection center there too. All tool panels fit the
available screen, with scrolling for layouts that need more space. Ask AI, QR
Code, Text Tools, and developer editors focus their input when opened.
Minimizing and restoring a popup preserves the active text field, and popup
transitions respect Reduce Motion. Utility, QR and text editors preserve literal
quotes and dashes while typing, so macOS prose substitutions cannot break code.

Long selections show a short preview and a character count while keeping the
complete input, up to 500 KB. Above 64 KB, rich parsing is deferred until the
tool opens so the palette stays responsive. Selections above 500 KB show a clear size notice and
open tools with empty input; they are never silently truncated. Clear the
selection or use clipboard text directly from the palette.

The floating toolbar and palette also provide:

- **Fix Spelling & Grammar**, **Improve Writing**, **Make Shorter**, switch to a
  **Professional** or **Friendly** tone, **Summarize**, **Explain**, or
  **Translate to English** — one click each.
- Capture an **area**, **window**, **screen**, or **scrolling page**, then
  annotate, mask (opaque colours and patterns), erase parts of annotations,
  zoom, OCR, copy, or save the result.
- Start **screen recordings** from the same capture overlay, with configurable
  audio, cursor, click, keystroke, privacy, countdown, and quality defaults,
  delivered as a movie or a silent GIF. **Video to GIF** converts any movie on
  your Mac locally.
- Type your own instruction ("make this a bullet list", "rephrase as a tweet", …).
- Watch the answer stream in, then **Copy** it or **Replace** the original
  selection in place.

Open **Bello Box** from the menu bar for searchable access to screenshots, scrolling
capture, recording, World Clock, QR codes, and Text Tools. QR and Text Tools also
work with text you type or paste, without selecting text in another app.

**World Clock** follows the current time until you choose a planning time. Enter
an exact time, drag or scroll the timeline, compare date changes across
locations, then use **Copy Times** to share the comparison. **Now** returns to
the live clock. The meeting planner and location cards use text and symbols as
well as color to distinguish working hours, fringe hours, and night. Press
**⌘L** to add a location, then type, use **↑/↓**, and press **Return**; **Esc**
cancels. **⌘N** returns to live time and **⇧⌘C** copies the comparison.

**⌘J** opens the World Clock **Copilot**. Ask about the selected time and your
locations ("Is 9 AM Berlin too early for Sydney?", "Find a slot today that works
for everyone", "Add Tokyo and make it the reference"). Each question is sent to
your configured provider (OpenAI-compatible, Anthropic-compatible, or the local
Codex app-server) together with the selected instant and every location's
local time, only when you press **Send**. You can cancel a pending question and
retry after an error. When the answer proposes a time, locations, or a
reference, an **Apply** button shows exactly what would change; nothing is
applied until you choose it, and unknown time zones or implausible dates are
dropped before they can be applied. The conversation lives in memory for the
window and is discarded when it closes.

In the screenshot editor, **⌥⌘1–9** selects annotation tools, **⇧⌘C** copies the
image, and **⌘S** saves it. The image-options menu shows pixel dimensions and an
undoable **Reset Crop** action. The Text Reader can save recognized text or
Markdown to a file. Text Tools offers **Use as Input** for chaining transforms,
and **Reset** restores the original input.

## Developer tools

All transformations run locally. Results can be copied, chained with **Use as
Input** where appropriate, or used to replace a captured selection. Automatic
selection capture uses Accessibility; apps that do not expose their selection
can use copy followed by **Use Clipboard**.

| Tool | What it does |
| --- | --- |
| JSON Tools | Pretty-print, minify, validate, sort keys, and retain key order and large numbers exactly. Comments, trailing commas, single quotes and Python values are corrected, and the tool says what it changed. |
| Compare Text & JSON | Line, word, or JSON-field differences, with line numbers and the changed words marked inside a line, for texts up to 60,000 lines; hide what is equal, copy the difference as a patch, or pin text for comparison with a later selection. |
| Inspect JWT | Decode headers and claims and explain expiry dates. Type a secret or paste a public key (PEM, certificate, JWK or JWK set) to check HS, RS, PS, ES and EdDSA signatures on the Mac; without a key the signature is **not** verified. The key is never saved. Encrypted JWE is not supported. |
| Regex Tester | Live ICU matches, capture groups, highlighting, extraction, and replacement. |
| URL & Query Editor | Edit scheme, host, port, path, fragment, and repeated query parameters without dropping flag parameters. |
| Timestamp Converter | Unix seconds to nanoseconds, ISO, RFC 2822, HTTP, log and written dates, time zones, ISO weeks, skipped and repeated hours, and differences between two times. |
| Cron Schedule | Standard five-field cron, whole crontab lines, schedules with seconds, Quartz and AWS forms, names/ranges/steps, a plain-language summary when the schedule has an exact one, and the next five runs in a chosen time zone, including daylight-saving transitions. |
| Convert JSON, YAML & CSV | Convert structured data, choose a CSV delimiter, and preview rows as a table. |
| Snippets & Templates | Save local templates and fill custom fields plus `{{selection}}`, `{{date}}`, `{{timestamp}}`, and `{{uuid}}`. |
| HTTP & cURL | Import a cURL command as browsers copy it, or a `fetch(…)` call, edit URL/method/headers/body, and explicitly choose **Send**. Inspect responses and redirects; cancel in-flight requests; copy the request as cURL, JavaScript, Python, Swift, or Go. |
| Developer Generators | UUIDs (v4 and v7), ULIDs, passwords, secure random strings, sample text, Unix timestamps, and synthetic records in line, JSON, or CSV form. |

| Calculator | Arithmetic, powers, parentheses, constants, and functions; radians and 15 significant digits. |
| Unit Converter | Length, mass, temperature, data, duration, and speed. Type or select "5 km" or "72 °F" and the units are picked for you; compatible unit pickers and a swap action. |
| Number Base Converter | Exact binary/octal/decimal/hex integers; 0x, 0b and 0o set the base, and grouped digits are read, including values beyond 64 bits (up to 256 input digits). |
| Color Converter | HEX/RGB/HSL, alpha, and a live sRGB swatch. |
| Contrast Checker | Text/background sample and unrounded WCAG AA/AAA thresholds for normal and large text. |
| CSS Gradient Builder | Two colors, angle, a live gradient, and copyable CSS. |
| Markdown Preview | GitHub-style Markdown offline: nested, numbered and task lists, tables, quotes, code, strikethrough, and links; copy it formatted or as safe HTML. Raw HTML is escaped and images are not fetched. |
| JSON Path | Find values with JSONPath (`$.users[?(@.active)].name`), a jq path (`.users[].name`), or a pointer (`/users/0/name`): wildcards, slices, filters, and any depth. A path that finds nothing says where it stopped. |
| Flatten & Unflatten JSON | Reversible typed path entries that retain arrays, empty containers, and scalar types. |
| JSON to Code | Infer TypeScript, Swift, Kotlin, Go, Python, or Rust types from all samples, named after their fields, including missing/null fields and mixed values. |
| SQL INSERT Builder | JSON records to PostgreSQL or SQLite text; quoted identifiers/literals and missing fields as NULL. Never executes SQL. |
| XML to JSON | The object you would write by hand: repeated elements become lists, attributes get an `@`. An ordered tree keeps mixed content exactly. DTDs/entities are rejected. |
| Unicode Inspector | Code-point names, UTF-8/UTF-16 bytes, grapheme counts, and NFC/NFD/NFKC/NFKD normalization. |
| String Literal Escaper | JSON quote/unquote, Swift string literals, and POSIX shell arguments. Never executes generated text. |
| Extract Links & Emails | Local detection, original text, and optional duplicate removal. |
| List Set Operations | Union, intersection, A minus B, B minus A, and symmetric difference; exact/trim/case-insensitive matching. |
| Semantic Versions | Strict SemVer 2.0 comparison and stable sorting; numeric prereleases and build metadata handled correctly. |
| IPv4 Subnet Calculator | CIDR network, mask, wildcard, broadcast, address range, and host count, including /0, /31, and /32. |
| Chmod Permissions | Editable octal/symbolic permissions, read/write/execute grid, special bits, and a command to copy. Does not change files. |
| HMAC Signer | SHA-256/SHA-512, UTF-8 or hex keys, hex/Base64 output; masked key kept only in the palette draft. |


The catalog has **41 commands**, with developer tools grouped on Home. Every new
utility has editable palette inputs and options; **Example** loads sample data
and resets its options. **Return** opens the same draft and result in the full
tool. Switching rows does not discard edits, copy text, or send anything.

Tool-specific limits keep previews responsive: code inference accepts 5,000 JSON
values, typed JSON paths accept 20,000 values (8 KB per path), Unicode inspection
accepts 4,000 code points. A limit shows an
error instead of silently dropping content. Generated types are a starting point,
not schema validation: large integers become `Decimal` in Swift, and TypeScript uses
JavaScript `number`, so check numeric ranges for your application. In plain JSON made from XML the order of
text between elements is lost (a note says so); choose Ordered tree to keep it. Comments and processing instructions are omitted.

CSV requires unique column names in its first row. Values remain strings unless
type inference is enabled; null/missing cells export as empty and nested values
as JSON. YAML merge keys and several documents in one file are read; duplicate
keys and recursive aliases are rejected instead of silently changing their meaning. JSON/YAML/CSV input
is bounded to keep the palette responsive.

cURL import supports common request/header/data/JSON/URL/authentication/cookie
options, including attached values. It never executes a shell and does not read
files. Unsupported options produce an error. HTTP requests run only on **Send**,
show redirects without following them, limit the response preview to 2 MB, and
do not save request or response history. Snippets are saved only when requested
in `~/Library/Application Support/BelloBox/Snippets.json`.

## Bring your own AI

Bello Box does not ship a model or an API key. In **Settings** you choose:

- **Provider** — OpenAI-compatible, Anthropic-compatible, or local Codex app-server.
- **Model behavior** — temperature and reasoning effort are saved separately for
  each provider, endpoint, and model. Choose **Model default** to omit an optional
  parameter entirely, including for models that reject temperature. Switching
  models restores that model's choices; **Reset** affects only the current model.
  Anthropic offers model-default, off, adaptive, or budgeted thinking, plus an
  output token limit; explicitly enabled thinking omits temperature and leaves
  room for the answer. Codex keeps its own per-model reasoning effort.
  These options apply to Ask AI, World Clock copilot, and confirmed AI OCR
  (HTTP providers only). **Test connection** sends a short hello with the current
  options and shows the provider's error if a model does not support them.
- **Endpoint** — any base URL. Works with the OpenAI and Anthropic APIs as well
  as OpenRouter, Groq, together.ai, and local servers like Ollama or LM Studio.
- **Model** and **API key** (the key is stored in your macOS Keychain).
- **Codex options** — model and reasoning effort through `codex app-server`,
  using your existing Codex login.
- The **system prompt** that shapes every transformation.
- Optional **selection toolbar**, **launch at login**, and global shortcuts for the command
  palette, screenshots, and recordings.

A **Test connection** button verifies your configuration. For screenshot OCR,
Mac OCR runs locally with Apple Vision. LLM OCR is optional and always asks
before uploading the redaction-aware image to your configured provider.

## Permissions

Bello Box needs **Accessibility** access to read the selected text and paste
replacements back. macOS will prompt on first launch, or grant it under
*System Settings → Privacy & Security → Accessibility*.

Screenshot capture needs **Screen Recording** permission. Bello Box requests it
lazily when you use the screenshot tool. Annotation, scrolling stitch, and Mac
OCR stay on your Mac.

## Requirements

- macOS 13 (Ventura) or later.

## Updates

Bello Box updates itself via [Sparkle](https://sparkle-project.org). Use
*Check for Updates…* in the menu-bar menu.

---

© 2026 Belloware.
