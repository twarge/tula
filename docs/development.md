# Developing Tula

Tula is a native macOS/iOS SwiftUI client for ERPNext. **Read-only by
default** — the reading transport can only issue GET requests to whitelisted
read APIs. Writing goes through a separate client that exists only while the
toolbar lock is open: off at launch, relocked when the connection settings
change, and unavailable in demo mode. Even then it can call only an
enumerated list of the Frappe methods Desk itself uses — comments,
assignments, tags and the rest of the collaboration surface; submit, cancel,
workflow actions, rename, duplicate and delete, each confirmed first; field
editing; creating and amending documents; and list settings and bulk actions.
See §6 of [ARCHITECTURE.md](ARCHITECTURE.md) for the whole write surface.

Instead of one hand-built screen per ERPNext feature, Tula replicates what
ERPNext's own web UI does: it renders generically from the server's metadata
(DocTypes, field types, layout breaks, report column definitions). Any
DocType, custom field, or financial report renders through the same handful
of generic SwiftUI views. See [ARCHITECTURE.md](ARCHITECTURE.md) for the full
mapping.

## Layout

- `ERPNextKit/` — Swift package: the GET-only read client and the gated write
  client, metadata models, layout parser, report engine, demo fixtures.
  `swift test` runs its tests.
  It also builds `tula-mcp`, an MCP server over the read client (below).
- `Tula/` — the multiplatform SwiftUI app (macOS, iOS and visionOS 27+).
- `Tula.xcodeproj` — the Xcode project (committed; edit it in Xcode).
- `Scripts/` — the App Store version check, the app icon generator, and the
  screenshot script with its kit (below).

## Building

```sh
open Tula.xcodeproj   # build & run the Tula scheme for My Mac or an iPhone
```

## Connecting

The app launches in **demo mode** (bundled sample data, no network). To
connect a real server: Settings (gear in the sidebar, or ⌘, on the Mac) → turn
off demo mode → enter the server URL plus an API key/secret (ERPNext: *User →
Settings → API Access*). For defense in depth, use a user that has only
read/report permissions: the server then refuses any write, even with the
lock open. Credentials are stored in the Keychain.

The server URL, and nothing else, syncs between your devices through iCloud's
key-value store, so a second device needs only the API key and secret (and
demo mode turned off). A URL arriving from another device is applied like an
edit in Settings: the connection is rebuilt and the write lock relocks.

## Asking Claude

`tula-mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server
that lets Claude query the same ERPNext site — documents, metadata and reports —
through the GET-only read client, so it cannot write.

```sh
swift build -c release --package-path ERPNextKit --product tula-mcp
ERPNextKit/.build/release/tula-mcp login      # URL + API key/secret → Keychain
claude mcp add tula -- "$PWD/ERPNextKit/.build/release/tula-mcp"
```

See [MCP.md](MCP.md) for the tools, Claude Desktop setup and demo mode.

## Screenshots

The screenshots in `docs/screenshots/`, which the README shows, are made by a
script, in light and dark, on the iPhone, the iPad and the Mac:

```sh
Scripts/screenshots.sh             # into build/screenshots/
Scripts/screenshots.sh --install   # and into docs/screenshots/ as AVIF
```

It takes `iphone`, `ipad` or `macos` to make only those, and `--no-build` to
use the last build. The Mac shots take the screen for a few seconds each and
need Screen Recording permission for whatever runs the script; they run last.
The script's header says which shots are kept by hand and why, and
`Scripts/screenshots/kit.sh`, shared with the other Twarge apps, has the
rest.

The app's screenshot mode is on only with `-ScreenshotMode YES` at launch: it
runs on the demo data without touching the Keychain or iCloud, hides the demo
dot, and takes `-ScreenshotRoute`, `-ScreenshotAmend`, `-ScreenshotNow`,
`-ScreenshotWindow` and `-ScreenshotAppearance`. See
`Tula/Support/ScreenshotMode.swift`.

## Launch hooks

Environment variables that open a screen directly, for checking a change
without clicking through (on a simulator, export them with a `SIMCTL_CHILD_`
prefix):

- `TULA_ROUTE` — the screen to open: `report:<name or title>`,
  `list:<DocType>`, `doc:<DocType>:<name>`, `tree:<DocType>`,
  `workspace:<name>`, `query:<report>` or `reports`.
- `TULA_EDIT_PREVIEW=1` — a document opens in an edit session, as a draft,
  without a write session (Save stays locked); lists offer Select.
- `TULA_NEW_PREVIEW=1` — a list opens its New sheet (Create stays locked).
- `TULA_AUTOOPEN_FILTER=editor` or `=<fieldname>` — a list opens its filter
  editor, or that quick filter's popover.
- `TULA_OMNIBAR=1`, with `TULA_OMNIBAR_QUERY=<text>` — the search bar opens,
  with that query typed.

On the Mac, `-useDemo YES` forces demo mode for one launch, leaving a
configured server alone.

## License

Copyright 2026 Twarge LLC. Licensed under the Apache License, Version 2.0;
see [LICENSE](../LICENSE) or https://www.apache.org/licenses/LICENSE-2.0.
