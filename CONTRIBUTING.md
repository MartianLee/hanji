# Contributing to Hanji

Thanks for your interest! Hanji is a native macOS (SwiftUI + TextKit 2)
markdown editor for local markdown vaults, with a Swift extension SDK.

## Building

```sh
swift build                 # build everything
swift run hanji             # run from SPM
./Scripts/bundle-app.sh && open Hanji.app   # build & launch a .app bundle
```

**Command Line Tools is sufficient** — full Xcode is only needed for XCTest,
Instruments, and code-signing. Minimum target: macOS 14; building needs a
Swift 6.1+ toolchain (Xcode 16.3+ / matching Command Line Tools). The only external
dependency is [GRDB](https://github.com/groue/GRDB.swift) (FTS5 search index),
isolated to the `MKSearchKit` target.

## Testing

This project does **not** use XCTest (Command Line Tools ships no XCTest). Tests
live in a tiny zero-dependency runner under `Sources/Checks`:

```sh
swift run Checks            # run all checks (what CI runs)
swift run Checks <Group>…   # run named groups, e.g. `swift run Checks LinkParser Tags`
swift run Checks --changed  # only the groups your uncommitted change can reach
./Scripts/e2e.sh           # headless end-to-end scenario + bundle + launch smoke
```

AppKit checks use transparent background windows by default and still need a
macOS graphical session. Run `HANJI_SHOW_TEST_WINDOWS=1 swift run Checks` to
inspect them visually. The separate e2e launch smoke test opens the real app.

`--changed` works the reach out from the sources: the files that differ from
`HEAD` (or `--base REF`), every module that depends on a changed one per
`Package.swift`, and the check files that import one of those modules or were
edited themselves. Groups marked `// slow` in `main.swift` (the long restyle,
paste and randomized-model runs) are listed but skipped unless you add `--slow`;
add it when you touch what they guard. A change to `Package.swift` or the shared
harness (`Expect.swift`, `ProbeSupport.swift`) runs everything.

Add a test by writing a `func myChecks()` (using `expect`/`expectEqual`) in a
`Sources/Checks/*.swift` file and registering `("MyGroup", myChecks)` in
`Sources/Checks/main.swift`. **Every change should keep `swift run Checks` green**
(currently 1294 assertions / 145 groups). Prefer pure, headless tests; UI behavior
that needs a window (e.g. drawing) is verified by screenshot during review.

Changing the editor's restyle, layout or widget pass (`MarkdownEditorView`'s
`refresh`, `restyle`, `updateWidgets`, `LivePreviewStyler.apply`)? Also run
`./scripts/caret-probe.sh` after `./scripts/bundle-app.sh`: it drives a built
Hanji through long plain and widget-heavy notes and checks the caret is actually
painted after each step (these bugs don't show in headless checks). It needs
Screen Recording and Accessibility access for the terminal and an idle Mac for
~3 minutes. For timing, `HANJI_PERF=1 .build/release/Checks EditorPerf` after
`swift build -c release --product Checks`.

## Architecture & where code goes

```
HanjiApp (exe) → { AppCore, EditorEngine, CoreRenderers, first-party plugins }
AppCore        → { VaultKit, ExtensionSDK, MarkdownCore, MKSearchKit }
EditorEngine   → { MarkdownCore, ExtensionSDK }
MKSearchKit    → GRDB           (the ONLY module allowed to import GRDB)
Plugins        → ExtensionSDK   (+ pure libs like TemplateKit) — never AppCore/the app
```

- **Pure logic** (parsers, formatters, query language) goes in dependency-free
  modules: `MarkdownCore`, `TemplateKit`. Keep it pure and fully checked.
- **Editor rendering** (Live Preview, widgets, fragments) is in `EditorEngine`.
- **Search / index / Dataview execution** is in `MKSearchKit` (the only GRDB user).
- **First-party features are plugins** built on the same SDK as third parties.

## Plugins (compile-time model)

Start with the [plugin starter kit](docs/plugin-review.md). Plugins implement
the public `Plugin` protocol and depend on `ExtensionSDK` plus pure libraries.
The generator creates a SwiftPM target and registers it in the shared
`PluginCatalog` used by Hanji and Checks.

```sh
python3 Scripts/new-plugin.py ReadingTimePlugin org.example.reading-time
swift run Checks PluginCatalog
```

Plugins are compiled into the app. Submit the module, manifest and catalog
edits together. Use Settings → Plugins to verify enable, disable and re-enable.

## Commits & PRs

- Keep `swift build` and `swift run Checks` green; add/adjust checks for behavior
  changes.
- Conventional-ish messages (`feat(editor): …`, `fix(search): …`, `docs: …`).
- One focused change per PR where possible; describe the user-visible effect.

## Known gaps / good first issues

See the roadmap and known limitations in [`README.md`](README.md#status--known-gaps).
Performance/correctness debt (large-vault async search, schema `field(path)`
index, `Tags.extract` skipping code fences, etc.) is tracked there and makes good
starter work.

## Notarizing a release

1. Have the Apple Developer Program account holder issue a
   [Developer ID Application certificate](https://developer.apple.com/help/account/certificates/create-developer-id-certificates).
   Install it on the Mac with the matching private key. In Keychain Access,
   export the identity including the key as a password-protected .p12 file.
2. In GitHub repository Settings → Secrets and variables → Actions, create
   these repository secrets. Keep the certificate, private key and passwords
   out of source control, issue comments and logs.

   | Secret | Value |
   | --- | --- |
   | MACOS_CERT_P12_BASE64 | Base64 of the exported .p12 file |
   | MACOS_CERT_PASSWORD | Export password |
   | SIGN_ID | Exact Developer ID Application identity name including the team ID, from `security find-identity -v -p codesigning` |
   | NOTARY_APPLE_ID | Apple Account email |
   | NOTARY_TEAM_ID | Team ID matching the identity |
   | NOTARY_PASSWORD | App-specific password for the Apple Account |

3. Set the Actions repository **variable** `REQUIRE_NOTARIZATION` to `true`
   to block releases if all secrets are missing. With the default setting,
   a completely unconfigured repository can still produce ad-hoc builds.
   Partial settings always stop the build.
4. Add the version to CHANGELOG.md, then push the corresponding new version
   tag. The workflow imports the identity, signs both executables with a
   secure timestamp and hardened runtime, submits to Apple, checks for
   acceptance and staples the ticket. It verifies the extracted ZIP before
   creating the draft. Review the draft before publishing.

For local checks, set the four signing and notary variables from the table
using a private environment with the identity in your keychain. Run
`REQUIRE_NOTARIZATION=true ./Scripts/check-signing.sh` before building.
This checks local configuration without contacting Apple. To verify a
download with its adjacent .sha256 file, run
`./Scripts/verify-release.sh Hanji-0.1.2.zip 0.1.2 notarized` with the
actual version. See [Apple's notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
