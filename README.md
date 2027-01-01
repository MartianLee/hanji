# Hanji.md

A native macOS markdown editor that opens your **markdown vaults** — built with
SwiftUI + TextKit 2, with a Swift extension SDK. Local-first, fast, no account.

> *Hanji* (한지) is Korean mulberry paper — documents written on it last a
> thousand years. A folder of plain `.md` files is the same bet: the notes
> outlive whatever app happened to edit them.

![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)
![Platform: macOS 14+](https://img.shields.io/badge/Platform-macOS%2014%2B-lightgrey.svg)
![Swift 6.1+](https://img.shields.io/badge/Swift-6.1%2B-orange.svg)

![Hanji — Live Preview with syntax-highlighted code, backlinks and calendar panels](docs/images/editor.png)

## Why

A folder of plain `.md` files is a great, portable store for notes — no database,
no lock-in, the files are the source of truth. Hanji is a **native** editor
for that kind of vault: a TextKit 2 engine with incremental Live Preview, and an
extension model written in **Swift** rather than JS. It reads the vault config
already sitting in your folder (periodic notes, templates) instead of asking you
to set everything up again.

## Performance

Typing stays fast in long notes, including ones full of code blocks and tables.
A keystroke restyles only the lines it reached. The parser picks up from the
edit and stops as soon as it's back in step with what it read last time.
Rendered blocks (code, tables, rules) keep their measured size instead of being
rebuilt.

Measured on an Apple M5 Pro, macOS 26, release build. Each figure is the median
of 15 keystrokes in the middle of the note, timed from the key press until the
note is restyled and laid out.

| Note | Size | Keystroke | Return |
|---|---:|---:|---:|
| 4,000 lines: headings, prose, lists | 110 KB | 15 ms | 16 ms |
| 4,000 lines: the same plus code blocks, tables, rules | 100 KB | 18 ms | 19 ms |
| 20,000 lines: headings, prose, lists | 560 KB | 62 ms | 62 ms |
| 20,000 lines: the same plus code blocks, tables, rules | 510 KB | 78 ms | 80 ms |

Pasting (⌘V) is timed until everything pasted is styled and rendered.

| Pasted | Paste | Undo |
|---|---:|---:|
| 50,000 characters of mixed markdown | 0.33 s | 0.05 s |
| 200,000 characters of mixed markdown | 1.2 s | 0.18 s |

`swift run Checks` fails when:
- a keystroke in a 4,000-line note takes over 60 ms (in the debug build);
- a keystroke restyles more than 2% of the note, or rebuilds a rendered block;
- a paste goes over its time limit, or its time grows faster than linearly with
  its size.

To reproduce the tables:
`swift build -c release --product Checks && HANJI_PERF=1 .build/release/Checks EditorPerf`
(and `PastePerf`).

## Features

**Editing (Live Preview)**
- Caret-aware Live Preview: headings, bold, italic, inline code, links &
  wikilinks, blockquotes, callouts, frontmatter — markers reveal on the line
  you're editing.
- Rendered bullets (`•`) and clickable task checkboxes (☐ / ☑).
- **`#tags`** drawn as pills (`#일기`, nested `#project/hanji`); click one to
  list the notes that carry it. Tags in code aren't tags.
- Bullet, task, and **numbered** lists continue on Return (numbers increment);
  Return within the text splits the item. On an empty item, Return moves up
  one level or exits the outermost list. Tab / ⇧Tab nests or un-nests the
  current item or selected list rows together, renumbering siblings.
- Fenced code blocks render as a full-width slab with **syntax highlighting**
  (Swift, JS/TS, Python, JSON, shell + a C-like fallback). A block nested in a
  list item (the `    ```swift` under `- ` that GitHub READMEs use) is code
  too, its slab starting under the item's text.
- Inline images, **mermaid** diagrams, and horizontal rules render in place.
- `~~strikethrough~~` and `==highlight==`; **footnotes** (`[^1]` shows as a
  raised mark — click it to reach its `[^1]:` definition, and the label to come
  back).
- **Math**: `$…$` is set in STIX italic; a `$$` block (or ```` ```math ````)
  renders as a formula with KaTeX — loaded from a CDN, so it needs network
  access, like mermaid.
- **Tables** (GFM pipe tables) render as a grid — column alignment, and
  bold / links / `code` / tags inside cells (`[[note\|alias]]` works); the
  source comes back while the caret is in the table.
- Editable inline file title; clicking a `[[wikilink]]` or `[text](note.md)`
  opens the target note, and `[text](https://…)` opens the page in your browser.
- **Embeds**: `![[Note]]` (or `![[Note#Heading]]`) on its own line shows that
  note, rendered, in a card. **Link previews**: rest the pointer on a link with
  ⌘ held (in reading mode, without) to see the note in a popover.
- **Reading mode (⌘E, or the toolbar's book button)** per tab: the note fully rendered, the caret's line
  included, and not editable — checkboxes still toggle. Kept through links
  and Back/Forward in the tab, and when the vault is reopened.
- **Outline** panel (right sidebar): the note's headings, indented by level;
  click one to jump there (its line at the top), and the section you're
  reading is highlighted.
- **Find & replace in the note** (⌘F, ⌘G / ⇧⌘G, ⌥⌘F) using AppKit's find bar.
- **Autosave** (debounced, off the main thread) with external-edit **conflict
  detection** and a non-modal reload / keep-mine banner; ⌘S saves on demand.

**Workspace**
- **Tabs and split panes**: drag to reorder, drop a tab on either edge to split,
  or send the active tab to the next pane with ⌥⇧⌘← / ⌥⇧⌘→.
  **Pin** a tab (its context menu or File ▸ Pin Tab) to keep it from
  closing. Each tab goes back to where its note was left (caret and scroll)
  when you return to it, and the vault reopens with the tabs, split and
  places it had.
- **`[[` link suggestions**: type `[[` and pick a note (↑/↓, Return or Tab);
  the link is closed for you, and a name two notes share links by path.
- **Back / forward**, as in Obsidian: opening a note shows it in the current tab,
  and each tab keeps its own history (⌥⌘← / ⌥⌘→, the toolbar arrows, or a
  mouse's back/forward buttons). A pinned tab, ⌘-click on a link, or
  "Open in New Tab" in the file tree opens a new tab instead. ⌘T opens an
  empty tab — no note is created — for the next note you open.
- Full file tree: sort, multi-select, drag-and-drop, rename, trash, undo, import.
- **Links follow renames**: renaming or moving a note (or a folder) rewrites
  every `[[link]]`, embed and markdown link to it across the vault, in the form
  it was written; the status bar says how many, and ⌥⌘Z undoes the rename and
  the rewrites together.
- **Command palette (⌘P)**, **quick switcher (⌘O)**, **global search (⇧⌘F)** over
  a persistent SQLite FTS5 index (Korean-friendly trigram tokenizer). Search
  finds the notes that have all the words, wherever they are; `"some words"` finds
  them as written, `-word` leaves notes out, and `path:folder` and `tag:name` (or
  `#name`) narrow it down.
- **Vault-wide find & replace (⌥⇧⌘F)**: literal match with a case toggle, a
  confirmation that states how many occurrences in how many notes, and one
  **⌥⌘Z** that reverts the entire batch.
- Show or hide the file sidebar with **⌘B**; **Backlinks**, **Outline** and **Calendar** side
  panels on the right (collapsible, ⌥⌘B). Backlinks also lists **unlinked
  mentions** — notes naming the note without a link (`한지는` counts for
  `한지`) — each with a **Link** button.
- Settings: editor font size, recent vaults, and **live plugin toggles**.

**Plugins / SDK (compile-time, Swift)**
- [Developer starter kit](docs/plugin-review.md) with a module generator,
  a working command and sidebar, and lifecycle checks for every catalog plugin.
- First-party: **Journal** (daily → yearly notes, previous/next, settings
  tab), **Templates**, **Backlinks**, **Outline**, **Calendar**, Word Count — all built on
  the same `ExtensionSDK` third parties would use, and each can be switched off
  completely in Settings ▸ Plugins.
- **Queries** in `dataview` code blocks: `LIST` / `TABLE` with `FROM #tag` /
  `"folder"`, `WHERE`, `SORT`, frontmatter fields, and `file.name` /
  `file.mtime` built-ins.
- SDK surfaces: ① code-block renderers, ② metadata queries (backlinks / index
  updates), ③ commands + sidebar + settings tabs, ④ services one plugin offers
  another, and workspace note actions.

**AI tools and other apps**
- Notes are plain files, so any AI tool can edit them. What it changes in an open
  note is marked in green while you stay where you were reading; ⌘Z takes it back.
- **Version history** (File ▸ Version History…) compares a note with what it said
  before, line by line, and restores any version. File ▸ **Changes by Other Apps…**
  lists what was changed, made or deleted from outside, across the vault. Versions
  are kept on this Mac only, outside the vault, for 90 days and up to 200 MB, in
  `~/Library/Application Support/hanji/history`; delete that folder to clear them.
- **MCP server**, read-only: search (with all the search operators), read a note or
  one section of it, backlinks, tags, and show a note in Hanji. Settings ▸ AI Tools
  has these to copy:

  ```sh
  claude mcp add --scope user hanji -- /Applications/Hanji.app/Contents/Helpers/hanji-cli mcp
  codex mcp add hanji -- /Applications/Hanji.app/Contents/Helpers/hanji-cli mcp
  ```
- **Command line**: the same `hanji-cli` has `search`, `read`, `backlinks`, `list`,
  `tags` and `open` (`--help` for more). It uses the vault last opened in Hanji, or
  `--vault PATH`.
- **Addresses**: `hanji://open?path=Folder/Note.md` (or `note=Name`, with
  `&heading=…` or `&line=…`), `hanji://search?query=tag:work report` and
  `hanji://changes`; `&vault=Name` picks a vault opened before. A note's context
  menu has Copy Hanji Link. They show things and never change a note.

**Vault compatibility** — opens existing markdown vaults; Journal reads and
writes the vault's `periodic-notes` config (folder, date format, template);
Templates renders the common `<% tp.* %>` template syntax (core date/file
functions); Queries runs a subset of the `dataview` query language. Hanji is an
independent project, not affiliated with Obsidian or with the authors of the
community plugins whose formats it reads.

![Tasks, bullets, and the editable inline title](docs/images/tasks.png)

## Build & run

```sh
swift run hanji                              # run from SPM
./Scripts/bundle-app.sh && open Hanji.app    # build & launch a .app bundle
swift run Checks                             # run the test suite
```

**Command Line Tools is sufficient** to build and run — full Xcode is only needed
for XCTest, Instruments, and code-signing. Minimum target: **macOS 14**; building
needs a **Swift 6.1+** toolchain (Xcode 16.3+ / matching Command Line Tools),
because GRDB 7 declares `swift-tools-version:6.1`.

### Installing the app

Download `Hanji-<version>.zip` from [Releases](https://github.com/MartianLee/hanji/releases),
unzip it and move **Hanji.app** to Applications. Builds aren't notarized yet,
so macOS blocks the first launch: either run
`xattr -dr com.apple.quarantine /Applications/Hanji.app`, or try to open it
once and choose **Open Anyway** in System Settings ▸ Privacy & Security.
Building from source (above) avoids this.

To cut a release, push a `v*` tag: the Release workflow runs
`Scripts/release.sh` and opens a draft GitHub release (signed and notarized
when the [Developer ID and notary settings](CONTRIBUTING.md#notarizing-a-release) are complete). The only external dependency is
[GRDB](https://github.com/groue/GRDB.swift) for the search index; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Architecture

```
HanjiApp (exe) → { AppCore, EditorEngine, CoreRenderers, first-party plugins }
AppCore        → { VaultKit, ExtensionSDK, MarkdownCore, MKSearchKit }
EditorEngine   → { MarkdownCore, ExtensionSDK }
MKSearchKit    → GRDB           (the only module that imports GRDB)
HanjiCLI (exe) → AgentTools → { VaultKit, MKSearchKit, MarkdownCore }
Plugins        → ExtensionSDK   (+ pure libs like TemplateKit) — never AppCore/the app
```

Pure, dependency-free logic lives in `MarkdownCore` / `TemplateKit` and is fully
covered by `swift run Checks` (a zero-dependency runner — Command Line Tools ship
no XCTest). See [`CONTRIBUTING.md`](CONTRIBUTING.md) and the design records in
[`docs/`](docs/).

## Status & known gaps

v0.1 — early, and under active development.

- **Not built yet**: export / print.
- Vault-wide replace is literal only — no regex, and no per-occurrence review;
  it replaces every match at once (⌥⌘Z reverts the whole batch).
- A few interactions (link-click navigation, checkbox toggle) are verified by
  logic/tests but were hard to exercise with synthetic input during development
  — please report anything off.
- Performance/correctness debt being tracked: async search for very large
  vaults; a one-time full-vault read when an iCloud vault is first opened.
  Contributions welcome — see
  CONTRIBUTING.

## License

[MIT](LICENSE) © 2026 MartianLee
