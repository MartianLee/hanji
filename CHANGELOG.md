# Changelog

All notable changes to Hanji are documented here. The format is loosely
based on [Keep a Changelog](https://keepachangelog.com/); this project will use
[Semantic Versioning](https://semver.org/) from its first tagged release.

## [Unreleased]

## [0.1.1] - 2026-12-31

### Added
- Drag a note from the sidebar onto a tab to insert it before that tab,
  or onto the empty strip to append it. Dropping an open note selects its tab.
- Select multiple lines and use Tab or Shift-Tab to adjust their indentation.

### Fixed
- New notes and folders are created in the background with their chosen name.
  Renames and moves wait for pending saves and update links in the background.
- File change notifications refresh affected open notes without rereading
  every open document on the main thread.
- Fast tab drags and repeated drops preserve tab order and avoid duplicates.
- Wrapped bullets align with numbered items. Favorites, Recent notes and
  Daily note now share consistent spacing and icon alignment.
- Launching another copy of Hanji brings the existing instance forward.

### Developer changes
- AppKit checks use background windows by default. The launch smoke test
  builds in a temporary directory to keep the working app intact.

## [0.1.0] - 2026-12-30

First public release of Hanji, a local-first Markdown editor for macOS 14 and later.

### Highlights
- A centered writing column, adjustable typography, and light and dark palettes.
- Split numbered items with Return and indent or outdent selected list rows together.
- Vault-specific favorites and recent notes, daily note access, and save status.
- Language labels and copy controls on inactive code blocks.

### Plugin SDK
- A starter module, generator and shared catalog make it possible to contribute
  a plugin without editing app startup.
- Duplicate registration IDs are rejected. Disabling a plugin removes its
  renderers and closes registration for that activation. Daily-note providers
  can no longer clear another plugin's service.

### Editor
- Reading mode (⌘E, the toolbar's book button, View ▸ Reading Mode, or the
  command palette): a tab shows its note fully rendered and takes no typing;
  checkboxes still toggle (#1).
- Reading mode hides code blocks' ``` fence lines; the code and its slab stay (#19).
- Outline panel in the right sidebar: headings indented by level, a click
  jumps there, the current section highlighted (#3).
- `~~strikethrough~~` and `==highlight==`.
- Footnotes: `[^1]` shows as a raised mark; a click goes to its `[^1]:`
  definition, and a click on the definition's label comes back.
- Math: inline `$…$` set in STIX italic; `$$` blocks (and ```` ```math ````)
  rendered with KaTeX.
- Note embeds: an own-line `![[Note]]` / `![[Note#Heading]]` shows the note
  rendered in a card.
- Link previews: resting on a link with ⌘ held (in reading mode, without)
  shows the note in a popover.
- Numbered lists keep counting: Tab nests an item as 1., Shift-Tab gives it back its
  place, and Return after an item copied in from elsewhere follows the list.
- A markdown table pasted as text is drawn as a table at once: it gets lines of
  its own and the caret lands below it. It used to stay as source, since the
  caret sat on its last row.
- ⌘← on a list item stops where its text starts, past the bullet or number;
  pressed again it goes to the start of the line, as in Obsidian (⇧⌘← selects the same way).
- Numbered items' text lines up whatever the number — 1., 4. and 10. alike — and
  with the item's wrapped lines.
- A note changed by another app while it's open — an AI tool, a sync — stays at
  the lines you were on, caret included. It used to jump to its end.
- Version history: File ▸ Version History… shows what a note said before, line by
  line, and puts any version back. File ▸ Changes by Other Apps… does the same for
  everything an AI tool, a sync or a script changed in the vault, notes it made or
  deleted included. Versions are kept for 90 days, up to 200 MB, on this Mac in
  `~/Library/Application Support/hanji/history` — also of notes deleted since.
- AI tools can use the vault: `hanji-cli mcp`, inside the app, is an MCP server that
  searches, reads and lists notes, finds backlinks and tags, and shows a note in
  Hanji. Settings ▸ AI Tools has the commands that connect it. The same
  `hanji-cli` does all of it from a terminal. None of it can change a note.
- `hanji://` addresses open a note (at a heading or a line), a search or other
  apps' changes from anywhere. They only show things; they can't change a note.
- What another app changes in an open note is marked in green, with a bar that
  steps through the places, and ⌘Z takes it back like any edit of your own. ⌘Z
  also brings back edits given up with "Reload from disk".
- ⌘Z only changes the note it's pressed in, and each note keeps its own undo
  while its tab stays open. After switching tabs it used to take the letters
  typed in one note out of another, which was then saved, or crash.
- Clicking a web or mail link (`[text](https://…)`, `mailto:`) opens it. It
  looked like a link but only placed the caret.
- A title that can't be used (another note has the name) says why, instead of
  quietly going back to the old one.

### Workspace
- Search finds notes that have all the words you type, wherever they are; it used
  to need them side by side. Notes with the words as typed come first, then the
  best matches, a title counting for more (#14).
- Search operators: `"some words"` exactly as written, `-word` to leave notes out,
  `path:folder`, and `tag:name` or `#name`, in any combination. With the replace
  row open the field is still taken as it is (#14).
- Search says how many notes it found, and how many matches each has (#14).
- ⇧⌘F, ⌥⇧⌘F and a clicked `#tag` show the file sidebar when it's hidden. Alerts
  show with it hidden too.
- ⌘T opens an empty "New tab" instead of creating an Untitled note, as in
  Obsidian; the next note opened (⌘P, ⌘O, a link) fills it. ⌘N still creates
  a note.
- ⌘T (File ▸ New Tab) opens a new note in a new tab, like ⌘N.
- Closing the window and clicking Hanji in the Dock brings the window back (a
  minimized one is restored). Hanji used to stay running with no window until quit.
- The toolbar no longer repeats the window title, and Back/Forward are smaller.
- Move Tab Left/Right is now ⌥⇧⌘← / ⌥⇧⌘→, so it no longer switches Spaces (#8).
- Renaming or moving a note or folder rewrites the links to it across the
  vault; the status bar reports the count, and ⌥⌘Z undoes both (#12).
- Backlinks lists unlinked mentions, each with a Link button (#12).
- Split view: clicking into the other pane — its text, its title or its tab —
  makes it the active pane and leaves it where it was. It used to jump to the
  top of the note with the caret at the start.
- Reopening a vault (or relaunching Hanji) brings back its workspace: every
  tab in both panes, which one each pane showed, the active pane, pins and
  reading mode, and each note's caret and scroll. Only pinned tabs came back
  before, the first one showing.
- Going back to a tab returns to where its note was left, caret and scroll,
  instead of the top.
- Quitting, switching vaults, closing a tab or leaving a note the moment an
  autosave finds the note changed on disk no longer drops the local edit: the
  note stays open with both versions to choose from (#21).
- ⌥⌘Z on a rename or move that can't be undone (another note took the old name)
  leaves the links to the note alone, says what is in the way and can be tried
  again; so can links or replaced text that couldn't be written back (#22).
- Creating a note over an existing one keeps the old one in place when the new
  one can't be written, or says where in the Trash it is (#22).
- Large vaults open and index faster: opening one no longer reads every note
  before showing it, the first search index grows in step with the vault instead
  of far faster, and a burst of saves costs at most one more scan. The file tree
  is refreshed in the background after a save (#23, #6).

### Plugins
- Settings ▸ Journal: a period that's switched off can be switched on again.
- Proper names in Settings ▸ Plugins, and no Korean left in the English interface
  (Calendar's Today, the query error).

### Core editing features
- Live Preview with caret-aware marker hiding: headings, bold, italic, inline
  code, links & wikilinks, blockquotes, callouts, frontmatter, lists & tasks.
- Rendered bullets (`•`) and clickable task checkboxes (☐ / ☑), centred on the
  text they label.
- `#tags` are recognised on their own: drawn as pills, clickable to search for
  the notes that carry them (a parent tag finds nested ones), and never taken
  from code.
- Numbered lists (`1. ` / `2) `); Return continues the list — same bullet and
  indent, numbers incrementing — and moves up a level or exits on an empty item.
- Fenced code blocks: full-width slab background + syntax highlighting
  (Swift, JS/TS, Python, JSON, shell, with a C-like fallback).
- Inline images (`![[file]]` / `![alt](path)`), mermaid diagrams, horizontal rules.
- Editable inline file title; clickable wiki/markdown links navigate.
- Find & replace inside the open note (⌘F, ⌘G / ⇧⌘G, ⌥⌘F) via AppKit's find bar.
- Save on ⌘S, in addition to autosave.
- Autosave (debounced, off-main) with external-edit conflict detection and a
  non-modal reload/keep banner.
- Edits aren't lost quietly:
  - a failed save is reported and the note stays unsaved;
  - ⌘Q and switching vaults first save everything, and ask before dropping
    anything they couldn't save;
  - a note deleted or moved outside Hanji while it had unsaved edits stays
    open with "Save again / Close without saving";
  - tabs follow renamed and moved folders.
- Notes that aren't UTF-8 are left closed rather than opened blank.
- Nested task checkboxes toggle; checkbox toggles undo with ⌘Z.

### Workspace
- Full file tree (sort, multi-select, drag-and-drop, rename, trash, undo, import).
- Pinned tabs: a pinned tab can't be closed until unpinned, and each vault
  reopens its pinned notes (renames and moves carry the pin along).
- Command palette (⌘P), quick switcher (⌘O), global FTS5 search (⇧⌘F).
- Vault-wide find & replace (⌥⇧⌘F): literal match with an optional case
  toggle, a confirmation showing how many occurrences in how many notes, and a
  single ⌥⌘Z that reverts the whole batch.
- ⌘B shows or hides the file sidebar; the Backlinks and Calendar panels sit in
  the right sidebar (⌥⌘B).
- Settings: editor font size, recent vaults, live plugin toggles.

### Plugins / SDK
- Compile-time plugin SDK (`ExtensionSDK`): code-block renderers, commands +
  sidebar, workspace actions, and the `MetadataQuerying` (backlinks/index) surface.
- First-party plugins: Journal, Templates, Backlinks, Calendar, Word Count.
- Journal: daily, weekly, monthly, quarterly and yearly notes;
  previous/next periodic note; a Settings tab that edits the vault's
  periodic-notes config. Switching the plugin off also removes the daily notes
  Calendar opens.
- SDK surfaces for plugin settings tabs, services one plugin offers another,
  and commands that appear only when they apply.
- Queries (`dataview` code blocks): `LIST`/`TABLE` with `FROM #tag`/`"folder"`, `WHERE`, `SORT`,
  frontmatter fields and `file.name` / `file.mtime` built-ins.

### Compatibility
- Opens existing markdown vaults; reads `periodic-notes` config; renders
  the common `<% tp.* %>` template syntax (core date/file functions).

### Security
- Mermaid diagrams render from a pinned, integrity-checked mermaid.js in a web
  view that allows no fetch/XHR, no remote images, and no navigation.
- Paths that come from vault content (periodic-notes and template settings)
  can't reach outside the vault; a rename can't move a note out of its folder.
- Parsers stay linear on crafted input: a note can't freeze the editor.

[Unreleased]: https://github.com/MartianLee/hanji/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/MartianLee/hanji/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/MartianLee/hanji/releases/tag/v0.1.0
