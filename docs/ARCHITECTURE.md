# Tula — a native ERPNext client, read-only by default

**Goal:** a macOS/iOS SwiftUI app that renders ERPNext's UI natively — starting with financial
reports (P&L) — without building a bespoke view per ERPNext feature, and without WebKit.

**Read-only by default:** the transport Tula reads with cannot write to the server, and
writing exists only behind a session lock, through an enumerated list of methods (§6). Both
are enforced structurally, not by convention.

---

## 1. Why a systematic mapping is possible

ERPNext is built on the Frappe framework, and Frappe's own web UI ("Desk") is **not**
hand-written per feature. It is a generic renderer driven by metadata:

- Every entity is a **DocType** (Account, GL Entry, Sales Invoice, …). A DocType's metadata —
  its fields, field types, labels, layout breaks, list-view columns, title field — is itself
  stored as documents and served over the API.
- Every screen in Desk is one of a small number of **view archetypes** (list, form, tree,
  report, workspace/dashboard) instantiated from that metadata.
- Every **report** returns a self-describing payload: typed column definitions plus rows.

So the correct native strategy is: **replicate the renderer, not the screens.** We fetch the
same metadata Desk fetches, and map each metadata concept to a SwiftUI component. New DocTypes,
custom fields, and new reports on the server then appear in the native app with zero app code.

```
                 ┌────────────────────────────────────────────────┐
                 │                ERPNext server                  │
                 │  DocType meta   Report defs   Documents  Rows  │
                 └───────┬───────────────┬──────────┬────────┬────┘
                         │  (read-only HTTPS, token auth)    │
                 ┌───────▼───────────────▼──────────▼────────▼────┐
   ERPNextKit    │ ReadOnlyClient → typed models → normalization  │
                 │ DocTypeMeta · LayoutTree · ReportResult · Doc  │
                 └───────┬────────────────────────────────────────┘
                         │
                 ┌───────▼────────────────────────────────────────┐
   Tula app      │ Archetype views (generic):                     │
                 │  ReportScreen · ListScreen · DocumentScreen    │
                 │  each composed from FieldValueView registry    │
                 └────────────────────────────────────────────────┘
```

---

## 2. The three metadata layers we consume

| Layer | Frappe source | API | What it drives |
|---|---|---|---|
| **Schema** | DocType + DocField | `GET /api/method/frappe.desk.form.load.getdoctype?doctype=X` (returns the DocType *and* all child-table DocTypes) | Field labels, types, layout, list columns, link targets |
| **Data** | Documents | `GET /api/resource/{DocType}` (list) and `GET /api/resource/{DocType}/{name}` (single) | List rows, form values, child tables |
| **Reports** | Report doctype + report runner | `GET /api/method/frappe.desk.query_report.run?report_name=X&filters={…}` | Columns + rows + summary + chart config for any Query/Script report (P&L, Balance Sheet, GL, …) |

All three are GET requests. That is the foundation of the read path's guarantee: reading
can never write.

---

## 3. Field-level mapping: DocField → SwiftUI component

Frappe has ~40 field types. Each maps to a small renderer in a **field registry**
(`FieldValueView`), keyed by `fieldtype`. Unknown types fall back to plain text — the app
degrades gracefully instead of breaking on server customization.

| Frappe fieldtype | SwiftUI display rendering (editors: W3, §12) |
|---|---|
| `Data`, `Small Text`, `Phone`, `Autocomplete`, `Read Only` | `Text` |
| `Int`, `Float` | `Text` with number `FormatStyle`, trailing-aligned |
| `Currency` | `Text` with `.currency` format; currency code resolved from the field's `options` (another field naming the currency) or company default; trailing-aligned, monospaced digits |
| `Percent` | `Text` with percent format |
| `Date`, `Datetime`, `Time` | `Text` with date `FormatStyle` (Frappe wire format: `yyyy-MM-dd[ HH:mm:ss]`) |
| `Duration` | `Text` via `Duration.UnitsFormatStyle` |
| `Check` | `Image(systemName: "checkmark")` / empty (an image, not a `Toggle`, when displayed; the edit session's editor is the toggle) |
| `Select` | `Text`; status-like fields get a tinted capsule badge |
| `Link` | **`NavigationLink`** routing to `.document(doctype: options, name: value)` — this single rule makes the whole data graph navigable. Hovering (macOS) or long-pressing (iOS) any document link shows a quick-view popover (`DocumentQuickView`): title, status, `in_preview` fields, and the first child table's line items — the voucher's core costs without leaving the report |
| `Dynamic Link` | Same, doctype resolved from the sibling field named in `options` (GL's voucher_no → voucher_type), so report voucher columns navigate too |
| `Table` | Nested child-table section rendered by the same list machinery, using the child DocType's meta |
| `Table MultiSelect` | Desk's pill input, flowing with the regular fields: one lozenge per row, keyed on the child DocType's first Link field — a document link when reading; ✕-removable with link type-ahead when editing |
| `Text`, `Long Text`, `Code`, `JSON`, `Markdown Editor` | Scrollable `Text` (monospaced for code/JSON) |
| `Text Editor`, `HTML Editor`, `HTML` | Own lightweight parsing — **not** `NSAttributedString(html:)`, which spins up WebKit. Fields carrying a server-rendered `<table>` (tax breakup et al) are parsed (`HTMLTable`) and rendered as a native grid; other content strips to text |
| `Attach`, `Attach Image`, `Image` | Filename + `AsyncImage` for images (GET of `/files/...`) |
| `Color` | Color swatch + hex |
| `Rating` | Star row |
| `Section Break`, `Column Break`, `Tab Break`, `Fold` | **Layout, not content** — consumed by the layout parser (§4) |
| `Heading` | Section header `Text` |
| `Button`, `Signature`, `Geolocation`, `Barcode`, unknown | Hidden or plain-text fallback (buttons are actions, not data, and Tula runs none) |

## 4. Layout: Frappe's flat field list → a SwiftUI layout tree

Frappe encodes form layout *inline* in the field sequence: `Tab Break`, `Section Break`, and
`Column Break` fields partition the flat list. Desk parses this into tabs → sections → columns;
we do exactly the same, once, in `LayoutTree`:

```
[fields…] ──parse──▶ Layout
                      ├─ Tab("Details")
                      │   ├─ Section(label:, collapsible:)
                      │   │   ├─ Column([field, field, …])
                      │   │   └─ Column([field, …])
                      │   └─ Section …
                      └─ Tab("Accounting") …
```

Rendering rules:

- **Tabs** → segmented `Picker` (compact) / native `TabView`-style switcher.
- **Sections** → grouped `Form` sections (`GroupBox` on macOS), honoring `collapsible`.
- **Columns** → `Grid`/`ViewThatFits`: side-by-side on regular width (macOS, iPad), stacked on
  compact width (iPhone). One layout parser, adaptive presentation.
- **Fields** → `LabeledContent(label) { FieldValueView }`.
- Fields with `hidden == 1`, permission-restricted (`permlevel`), or empty values follow Desk's
  visibility conventions. `depends_on` expressions (on fields, sections, and tabs) are
  evaluated exactly as Desk does — as JavaScript against the document — via **JavaScriptCore**
  (`DependsOnEvaluator`): expression evaluation only, no web content, so the no-WebKit (UI)
  constraint stands. Unevaluable expressions fail open (we show more, never less). ERPNext's
  company-currency convention is mirrored too: `base_*` twins hide when conversion rate is 1.

This is the piece that makes "convert the UI component-by-component" real: **any** DocType —
including ones with custom fields added by the customer — renders correctly because layout is
data, not code.

## 5. View archetypes: Desk view → native container

| Desk view | Route (mirrors Desk URLs) | Native container |
|---|---|---|
| Workspace (sidebar + shortcuts) | `/app/{workspace}` | `NavigationSplitView` sidebar; workspace links/shortcuts → rows |
| List view | `/app/{doctype-list}` | macOS: `Table`; iOS: `List`. Columns = Desk's saved **List View Settings** for the DocType when configured (read via its settings document), else meta fields with `in_list_view`; title from `title_field`, status badge from `indicator` conventions |
| Form view | `/app/{doctype}/{name}` | Generic `DocumentScreen` from `LayoutTree` (§4) |
| Tree view (Chart of Accounts) | `/app/account/view/tree` | `List` + `DisclosureGroup`, children lazy-loaded via `is_group`/`parent_account` filters |
| **Query/Script report** | `/app/query-report/{name}` | Generic `ReportScreen` (§7) — this is the P&L path |
| Dashboard / Number Card / Chart | `/app/{workspace}` cards | Swift Charts + stat tiles (Phase 3; chart configs are also API-served metadata) |
| Print view | — | Out of scope for v1 (print formats are HTML templates; later: native `ImageRenderer` → PDF from the same layout tree) |

Navigation is a single `Route` enum mirroring Desk's URL scheme. Because every `Link` field
renders as a `NavigationLink(Route.document(…))`, deep navigation (report row → GL entry →
voucher → party) works uniformly with no per-feature code.

## 6. Read-only enforcement (three independent layers) and the write gate

1. **Type system (primary):** everything reads through `ReadOnlyClient`. It can *only* issue
   `GET`: it has no code path that builds a `POST`/`PUT`/`DELETE`, and its RPC calls are
   restricted to a compiled-in whitelist (`ReadMethod` enum) of known-safe read endpoints
   (`query_report.run`, `form.load.getdoctype`, …). Adding a write to it would require changing
   the kit's public API — it cannot happen by accident in a view. The one type that can send
   anything else is `WriteClient`, which exists only while the lock is open (below).
2. **UI:** while the lock is closed, no edit affordances exist. Field renderers are
   display-only (`Check` is an image, not a toggle; `Button` fields are never rendered), and
   editors appear only in an edit session, which needs the lock open.
3. **Server (recommended, defense in depth):** connect with an API key for a dedicated
   ERPNext user holding only `read`/`report` permissions, so even a bug cannot write.

**The write gate (shipped 2026-08-30).** Writes exist behind a session-only gate, built
exactly as prescribed below: `WriteClient` is the only type able to issue a non-GET request,
it can only call the enumerated `WriteMethod` whitelist, and it exists only while the user
has opened the toolbar lock (off by default, relocked on settings changes, unavailable in
demo mode). Comment attribution and self-assignment use the signed-in identity from
`frappe.auth.get_logged_user`. The whitelist has since grown wave by wave (§12): W1 added
the full collaboration surface (comments, assignments, tags, shares, likes, follow,
attachments, reminders) and W2 the document lifecycle (submit, cancel, delete, rename via
`update_document_title`, duplicate via `frappe.client.insert`, and metadata-driven workflow
transitions via `apply_workflow`) — every lifecycle action behind an explicit confirmation.
W3 added field editing as an explicit edit session, W4 document creation (Quick Entry,
full-form sheets, amend), and W5 settings & bulk — completing the write map. Every write
remains an enumerated operation behind the session lock.

**Haptics (Dec 2026).** `WriteClient` reports how each write ended (`onWriteEnded`) from
the one place a form post or an upload completes or fails, and `WriteGateFeedback` in the
kit counts what is worth feeling: the lock opened or closed by its toolbar button, and each
write the user asked for completing or failing. The lock closing itself on a settings
change counts as nothing, nor does the list sort saved silently behind a change of sort.
`RootView` plays a haptic as each count changes (`.sensoryFeedback`), felt on iPhone: a
heavy impact as the lock opens, a light one as it closes, and the system's success and
error for writes. A new `WriteMethod` is counted with no further code.

**For any further writes**: keep this structure — do not dilute `ReadOnlyClient`. Add a separate, explicitly-gated write client with its own
enumerated mutation whitelist (save/submit/cancel/amend), a distinct capability protocol
beside the read-only `DataSource`, and per-connection opt-in (ideally a separate
write-scoped API key). Writes stay server-authoritative — commands up, refetch truth down;
the cached `modified` timestamp doubles as Frappe's optimistic-concurrency token; editors
revalidate before opening and auto-refresh pauses during edits. Offline writes are ruled
out permanently: ERPNext's server-side compute (taxes, pricing, GL) makes client-side
merge infeasible, so offline remains read-only.

## 7. The report engine (P&L first)

`frappe.desk.query_report.run` returns a self-describing payload; one generic renderer covers
every financial statement:

```jsonc
{ "message": {
    "columns": [ {"fieldname":"account","label":"Account","fieldtype":"Data","width":300},
                 {"fieldname":"aug_2025","label":"Aug 2025","fieldtype":"Currency","options":"currency","width":150}, … ],
    "result":  [ {"account":"Income","indent":0,"has_value":true,"aug_2025":41200.0,"currency":"USD", …}, … ],
    "report_summary": [ {"label":"Net Profit","value":…,"indicator":"Green"}, … ],
    "chart": { … }
}}
```

Normalization handled by `ReportResult` decoding:

- Columns arrive as **dicts** (script reports) or legacy **`"Label:Fieldtype/Options:Width"`
  strings** (old query reports) → normalized to `ReportColumn`.
- Rows arrive as **dicts** or **positional arrays** → normalized to keyed rows.
- `indent` + `is_group`/`has_value` → hierarchical outline (P&L account tree) with
  indentation, bold group rows, and quoted `'Total …'` rows styled as totals.
- Column `fieldtype` reuses the §3 registry → currency columns are formatted/aligned exactly
  like currency fields everywhere else.
- `report_summary` → native stat tiles above the table; `chart` → Swift Charts (Phase 3).

**Filters.** Script-report filter *definitions* live in each report's client JS — the one
place ERPNext is not cleanly metadata-driven. Strategy:
- v1: native `FilterSet` definitions for the standard financial statements (company, fiscal
  year / date range, periodicity, cost center, accumulated) — they share one shape.
- v2: parse the `filters: [...]` array out of `query_report.get_script` (it's a JSON-ish
  literal) with a tolerant parser, falling back to v1 sets.

**Cell links.** Desk expresses a cell's destination in per-report JS formatters, which we
cannot run; `ReportDrillRules` re-declares the mappings for stock ERPNext reports. A
report that resolves its links *server-side* needs neither: any row key `link_<fieldname>`
in one of five shapes — `{doctype, name}`, `{list, filters}`, `{ledger: {account, project,
from_date, to_date}}`, `{report, filters}`, `{filters}` (this report, re-seeded) — is decoded
as `ReportLink` and navigates (`Route(link:)`; the last re-seeds the chips in place).
Desk's `align`, `bold` and `message` are honored the same way — the message's HTML
(headings, `<br>` lines, lists, bold/italic, links, Bootstrap `text-*` colors) parsed by
`HTMLRichText` and rendered natively, its Desk form/report links opening the native
screen. The DCAA module's *Incurred Cost Proposal Schedules* is the first report written to
this contract.

**Dashboard reports.** A DocType's form dashboard (`*_dashboard.py`) may list `reports`;
Desk shows them under Connections and opens each with the document as the dashboard's
`fieldname` filter. The Dashboard tab does the same (`DocumentPeriphery.reportLinks`).

Reports run with `ignore_prepared_report=1`; prepared-report support (large installs) can be
added later via its read-only status/fetch endpoints.

## 8. ERPNextKit module layout

```
ERPNextKit/
  Client/    ServerConfiguration (URL + token auth), ReadOnlyClient (GET-only),
             Endpoint (typed paths), ReadMethod (RPC whitelist)
  Meta/      DocTypeMeta, DocField, FieldType, LayoutTree, MetaStore (actor, cached)
  Data/      FrappeValue (heterogeneous JSON), Document, ListPage
  Reports/   ReportColumn, ReportRow, ReportResult, ReportService,
             FinancialStatementFilters (P&L / BS / CF / TB / GL)
  Demo/      DemoDataSource — fixtures shaped exactly like server payloads, so the app
             runs (and previews render) with no server; also the test corpus
```

The app talks to a `DataSource` protocol with two implementations: `LiveDataSource`
(ReadOnlyClient) and `DemoDataSource`. Credentials (API key/secret) are entered by the user in
Settings and stored in the Keychain; nothing is ever sent anywhere but the configured server.
The one exception is the server URL itself, which `SettingsSync` mirrors to the user's other
devices through iCloud's key-value store (never the credentials, and never a URL carrying any).

The same package builds `tula-mcp`, a Model Context Protocol server that exposes the read
path to Claude: `TulaMCPCore` (protocol and tools, over `any DataSource`) and the `tula-mcp`
executable (stdio, credentials). It reads through `ReadOnlyClient` and never constructs a
`WriteClient` — see [MCP.md](MCP.md).

## 9. Data freshness

Three tiers, of which the first two are implemented:

1. **Manual refresh:** toolbar refresh button (⌘R) on every screen, pull-to-refresh on iOS,
   with an "Updated HH:MM" stamp in the toolbar. Refreshes are silent — current content stays
   on screen until the new result arrives.
2. **Smart polling (`AutoRefreshModifier`):** while a screen is visible, poll
   `DataSource.latestModified(doctype)` — a one-row `modified desc` GET — every 45s and once
   on return to foreground; reload only when the timestamp moves. Every financial statement
   derives from **GL Entry** postings, so that single DocType is the change signal for all of
   them (`ReportDescriptor.changeSignalDoctype`); list/document screens probe their own
   DocType. Cost when idle: one tiny GET per interval, zero re-renders. Stays entirely inside
   the GET-only client, works on any ERPNext version, and does nothing in demo mode (the
   probe returns nil).
3. **Push (future):** Frappe's Socket.IO realtime channel (`doctype_subscribe` →
   `list_update`) can feed the same invalidate-and-reload path for sub-second updates. Costs:
   a Socket.IO client dependency, session-cookie auth on the handshake (token-auth support
   varies by version), and a wider transport surface — if added, it must be isolated in a
   listener that can only emit whitelisted subscribe events.

## 10. List filtering (design)

Desk's list filters are not hand-built per DocType either — they are generated from the same
metadata Tula already fetches, so the native filter UI can be one generic component set.

**Wire model.** Every filter is a `[fieldname, operator, value]` tuple passed in the list
endpoint's `filters` GET parameter — the transport Tula already uses, so filtering adds zero
new API surface and cannot violate the read-only guarantee. Frappe's operator vocabulary:
`=`, `!=`, `like`, `not like`, `in`, `not in`, `>`, `<`, `>=`, `<=`, `between`,
`is` (set / not set), `timespan` (named ranges like "last month"), and `descendants of` /
`ancestors of` for tree DocTypes (Account). `or_filters` (same shape, OR-combined) is also
GET-able for later.

**Metadata hooks.** Three drive the whole UI:
- `DocField.in_standard_filter` — the fields Desk shows as its sidebar "Filter By" quick
  filters (Status, Customer, Company, …). Tula renders exactly these as the quick-filter row.
- `fieldtype` — selects both the legal operator set and the value editor.
- `meta.sort_field` / `sort_order` — default sort; any field is sortable via `order_by`.

**Operator sets by fieldtype** (mirroring Desk):

| Fieldtype | Operators | Native value editor |
|---|---|---|
| Data / Text | like, not like, =, !=, is | `TextField` |
| Link | =, !=, in, not in, like, is (+ descendants of on trees) | autocomplete via `frappe.desk.search.search_link` (new whitelisted `ReadMethod`) |
| Select | =, !=, in, not in, is | `Menu` of the field's options |
| Check | = | Yes / No menu |
| Int / Float / Currency / Percent | =, !=, >, <, >=, <=, between, is | numeric field(s) |
| Date / Datetime | =, >, <, >=, <=, between, timespan, is | `DatePicker`(s) or named-range menu |

**Native components** (all generic, all metadata-driven):
1. **Quick-filter row** — one control per `in_standard_filter` field, rendered as menu
   chips under the toolbar. ⚠ Must respect the beta-SDK landmine (§ memory): no `Text`
   siblings beside menu pickers in an HStack — chips are self-contained `Menu`s.
2. **Filter editor** — an "Add Filter" popover/sheet: field picker (all presentable fields
   plus standard fields `name`, `owner`, `creation`, `modified`, `workflow_state`) →
   operator picker (table above) → value editor. Active conditions render as removable
   chips. One component serves every DocType.
3. **Link autocomplete** — `search_link(doctype, txt)` returns value/description pairs;
   reused later for report filters (§7 v2) and the ⌘K omnibar.
4. **Sort menu** — toolbar menu over the list fields, feeding `order_by`; macOS `Table`
   header-click sorting can map to the same server-side sort later.
5. **Persistence** — last-used conditions per DocType in UserDefaults (same pattern as
   child-table column prefs). Desk's server-side saved filters (the `List Filter` DocType)
   are *readable* with normal perms, so they can be offered as presets; creating them is a
   write, shipped in W5 behind the lock (§12).

**Suggested order:** quick filters first (small, most of the daily value), then the generic
editor + Link autocomplete, then saved-filter presets / `or_filters` / tree operators.

## 11. Pagination & caching (design)

**Pagination.** Lists load pages of 50 via `limit_start`; a cell `.onAppear` in the trailing
rows triggers the next page (SwiftUI `Table` rows materialize lazily on macOS, `List` on iOS).
Guards: one in-flight load, `hasMore` = full page returned, reset on sort/filter/search
change. Auto-refresh re-requests the full currently-loaded count from offset 0 so the dataset
never collapses under the scroll position. Total via `frappe.client.get_count` → "50 of 1,234".

**Caching tiers** (read-only client → no write-back to reconcile; `modified` is a universal
invalidation signal; everything keyed by server+user and wiped on `sourceGeneration` bump):

1. **Meta — in-memory `MetaStore` actor, session-long.** DocType bundles are refetched per
   screen today; caching them removes most traffic. Disk persistence optional (cold start).
2. **Lists/documents — memory, stale-while-revalidate.** Keep the last `Loaded` per screen
   key; show instantly on return, refresh silently (machinery already exists). No disk.
3. **Report snapshots — disk.** Last result per (report, filters) with timestamp → instant
   open with the "Updated HH:MM" stamp, silent re-run; GL Entry probe signals staleness.
   This is the offline-viewing tier.
4. **Link catalogs — memory + disk.** Link targets with ≤5,000 rows keep their complete
   option set locally (name + title, recency-ordered) so type-ahead filters with zero
   network latency; larger targets stay on live `search_link`. Revalidated once per
   session (reset by ⌘R) against a (count, max modified) fingerprint — the same probe
   pair auto-refresh uses; disk keys carry the server+user identity so catalogs never
   leak across sites.
5. **Never cached:** live autocomplete for large doctypes, counts, anything
   cross-identity. Credentials stay in the Keychain only.

## 12. Roadmap

**Shipped (Phases 1–2, Aug 2026):** read-only kit + report engine; generic report/list/form
renderers; the five financial statements; Desk-conformant forms (depends_on via
JavaScriptCore, card grouping, blank fields, base-currency twins, HTML→native tables, child
tables with Desk GridView columns, row-detail sheets); Desk-parity lists (title/status/ID/
modified recipe, saved List View Settings columns, saved sort + header/menu sorting, quick
filter chips incl. synthesized ID/Title, type-ahead link filters, detailed filter editor,
search, count, infinite scroll); auto-refresh probes; three-tier caching with offline report
snapshots; Open in Desk; demo mode; stable code signing.

### Phase 3 — the report long tail ✅ shipped Aug 2026

Today only the five standard statements run; ERPNext ships hundreds of reports (AR/AP aging,
stock, tax). All of them already work through the same `query_report.run` renderer — what's
missing is navigation and filters:

1. **Report browser** — list the `Report` DocType (readable) grouped by module in the
   sidebar; route every entry to the existing `ReportScreen`. (S)
2. **Report filter parsing** — fetch `query_report.get_script`, tolerantly parse the
   `filters: [...]` literal into native filter definitions (field/type/options/default/
   mandatory), rendered by the same field-registry controls as the list filter editor;
   fall back to the native financial-statement sets. (M) Rendered as labeled controls in
   the Filters inspector, where link and text filters apply on commit (pick, Return, or
   leaving the field) rather than per keystroke.
3. **Drill-down** — report → report routes with carried filters (P&L/BS account row → GL
   for that account and period), Desk's core accountant workflow. (S–M)
   Extended Aug 2026 beyond Desk parity: amount cells drill per period column
   (`FinancialPeriods` recomputes the server's `get_period_list` so a column fieldname like
   `mar_2025` maps back to its date range), the statement's project/cost center/finance
   book/currency scoping travels along, and the routed filters *seed* the General Ledger's
   own editable filter state (`GeneralLedgerFilterState`, Desk `route_options` semantics)
   instead of being pinned invisibly — the GL bar shows from/to date pickers and the
   account, so a drilled period can be widened in place. The GL request sends both
   `group_by` (≤ v15) and `categorize_by` (v16 rename) for version-independent grouping,
   and the grouping itself is a popover picker (`categorizeBy`). Sep 2026: Trial Balance
   rows drill to GL over the fiscal year (GL's own Opening/Total/Closing rows tie to the
   TB columns); Receivable/Payable accounts hand off to the AR/AP ageing reports as Desk
   does (`party_account` + `report_date`, per-period cells narrowing the as-of date); the
   generic report screen *seeds* drill options into its parsed filter chips (pinning only
   options with no matching filter) and sends MultiSelectList values as one-element
   arrays; and `ReportDrillRules` declares registry drills Desk implements as JS
   formatters — AR/AP Summary → detail by party, Trial Balance for Party → GL, Stock
   Balance → Stock Ledger by item/warehouse, Budget Variance actuals → GL with the
   column's month range parsed from its label.
4. **Report charts** — `query_report.run` already returns `chart` config; render with
   Swift Charts above the grid. (M)

### Phase 4 — navigation & document breadth ✅ shipped Aug 2026 (items 5–9; attachments preview and workspaces verified against live servers only)

5. **Workspaces as the sidebar** — read the `Workspace` DocType (links, shortcuts, cards)
   so the sidebar mirrors the server's own navigation; hardcoded Browse list becomes the
   fallback. Any module the server adds appears with zero app code. (M)
6. **⌘K omnibar** — `frappe.utils.global_search.search` → palette → existing Routes. (M)
7. **Tree views** — Chart of Accounts (plus Cost Center, Item Group, Warehouse) via
   `DisclosureGroup` outlines; `treeview.get_children` is already whitelisted. (M)
8. **Attachments** — authenticated image/PDF loading (token header ≠ `AsyncImage`),
   attachment list from the `File` DocType, Quick Look preview. High value for AP review
   of supplier-invoice attachments. (M)
9. **Form periphery** — docstatus badge (draft/submitted/cancelled, `amended_from` link);
   Connections tab counts → filtered-list routes; read-only comments/activity timeline
   (`_comment_count`, Comment/Version DocTypes); assignment/tag chips. (M–L)

   *Dashboard tab (Aug 2026):* the form dashboard is a native tab injected second in the
   tab strip, exactly where Desk puts it, fed by the three sources that drive Desk's:
   the `__dashboard` blueprint riding in the `getdoctype` payload (grouped transactions,
   default/non-standard link fieldnames, `dynamic_links` like party_type, `internal_links`
   whose names come off the document itself), `get_open_count` for both totals and open
   counts (orange badge), and `__onload.dashboard_info` from `getdoc` for party stats
   (Annual Billing / Total Unpaid, currency-formatted per company). Connection rows route
   to lists pre-filtered with the *correct* fieldnames (e.g. Payment Entry via
   `party` + `party_type`, not the default fieldname); internal links open a menu of the
   referenced documents. `getdoc` is read-only in intent — the server may record a
   "seen" bookkeeping entry, exactly as opening the form in Desk does.

### Phase 5 — dashboards, polish, distribution ✅ shipped Aug 2026

Shipped: workspace number cards + dashboard charts (Swift Charts), native PDF export,
precision-honoring formatting, between/timespan operators and server filter presets,
macOS Go menu (⌘1–5/⌘0/⌘F, with ⌘K as the omnibar's alternate and ↑/↓/Return driving
its results), manual refresh busts the meta cache, and CI imported from
calcium: a test+build workflow plus an App Store Connect upload pipeline (cloud signing,
version-train preflight) awaiting the five repository secrets. Deferred from this phase:
prepared-report polling and multiple server profiles.

10. **Dashboards** — Number Cards and Dashboard Charts via their whitelisted read methods
    + Swift Charts; workspace cards slot in from Phase 4. (L)
11. **PDF export** — `ImageRenderer` of the report grid → share/print; native re-render,
    not Desk print formats. (M)

    *Document print formats (shipped Aug 2026):* documents additionally get real Desk
    print formats — a printer menu on the form toolbar lists "Standard" plus the DocType's
    enabled Print Format documents (server default first, session-cached), and selecting
    one downloads the server-rendered PDF via `frappe.utils.print_format.download_pdf`
    (a pure authenticated GET — the print engine runs server-side, so no WebKit and no
    write) and opens it in Preview (macOS) / Quick Look (iOS). A non-PDF response (a
    format the server can't render, a missing wkhtmltopdf) surfaces as the server's own
    message. Letterhead selection is not exposed yet — the server default applies.
11b. **Statement filter parity** *(shipped Aug 2026)* — the standard statements' Desk
    filter bar is fully native: the script-report filters live in erpnext's bundled JS
    (not servable metadata), so `FinancialFilterState` models the whole conventional set —
    fiscal-year span or date range, finance book, presentation currency, cost center,
    project (sent as one-element MultiSelectList values), accumulated values, include
    default FB entries — all in one filter inspector off the toolbar's Filters button
    (a column on Mac and iPad, open by default and remembered on macOS; a half-height
    sheet on iPhone; the selection shows as the screen subtitle) and every field
    participating in cache identity. Desk's "Report View" (Growth/Margin, a
    client-side transform) stays deferred.

12. **Formatting fidelity** — honor field `precision`, System Settings number/date formats,
    accounting-style negatives. (S)
13. **Filter completeness** — `between`/`timespan` operators, `or_filters`, read-only
    presets from the server's `List Filter` DocType. (S–M)
14. **Prepared reports** — poll/fetch results for reports the server queues in the
    background (read-only endpoints). Needed for very large GL ranges. (M)
15. **Platform** — macOS menu commands + keyboard shortcuts (⌘1–5 statements, ⌘K, ⌘F),
    multiple server profiles, connectivity indicator, Developer ID notarized Mac build and
    TestFlight for iOS (certs already present), CI running `swift test` + both builds. (M)

### The write map (design — everything needed to complete the interface)

All writes stay behind the shipped gate (§6): enumerated operations only, session-only
unlock, server-authoritative, no offline writes ever. Five waves, each keeping the app
consistent if work stops after it:

**W1 — Collaboration completion (S–M). *Shipped.*** Rounds out what shipped:
share add/remove (`frappe.share.add/remove`), like toggle (`frappe.desk.like.toggle_like`),
follow (`document_follow`), assign to *others* (user picker over the existing `search_link`
on User; close/complete assignments), edit/delete own comments
(`update_comment` / delete Comment), attachment upload (multipart `upload_file` — the one
new transport shape `WriteClient` needs) and File delete, Remind Me (Reminder insert).

**W2 — Lifecycle without field editing (M). *Shipped.*** Submit and Cancel
(`frappe.client.submit/cancel`) with hard confirmations; **workflow actions** — fully
metadata-driven from the readable Workflow DocType (states, transitions, allowed roles) →
native action buttons; Delete (`frappe.client.delete`, confirmed with the document's name,
for cancelled/draft docs); Rename (`update_document_title`); Duplicate (fetch → strip
system fields → `frappe.client.insert`). As built: five new `WriteMethod` cases carry the
whole wave (the enumerated-REST-verb growth wasn't needed — every lifecycle operation has
a whitelisted method); the `LifecycleCluster` in the periphery bar shows workflow
transitions (which supersede plain Submit when a workflow is active), Submit/Cancel by
docstatus, and Duplicate/Rename/Delete behind a menu; the workflow state renders as the
document's status badge for everyone, locked or not. The server stays authoritative on
transition permissions — the client shows the current state's transitions and surfaces a
permission error if the user lacks the role.

**W3 — Field editing (L, the core). *Shipped.*** Edit mode on drafts (+ `allow_on_submit` fields on
submitted docs); the field registry grows editable counterparts per fieldtype (TextField /
TextEditor / numeric with formatters / pickers / Toggle / Select Picker / Link type-ahead
reusing the filter-chip search / editable child-table rows, in the grid and via the
row-detail sheet / file picker for Attach; HTML fields edit as plain text in v1);
enforcement becomes real:
`read_only`, `reqd`, `set_only_once`, permlevels, `read_only_depends_on` and
`mandatory_depends_on` through the existing JavaScriptCore evaluator; save via PUT with the
cached `modified` token (optimistic concurrency — TimestampMismatch → reload banner, draft
lost in v1); auto-refresh pauses during an edit session. **Server-computed fields rule:**
the client does only convention-safe math (amount = qty × rate); taxes, pricing rules, and
totals refresh from server truth on save, displayed as such. (Relaxed in one place since:
a picked item's line rate, see *Item details on pick* below.)

*As built:* an explicit edit session (pencil in the periphery bar while unlocked) rather
than always-live fields — an observable `EditSession` (draft dict + draft-backed
depends_on evaluator + the editability rules) rides the SwiftUI environment, so the whole
form chain switches to editors without threading bindings, and a child-row sheet composes
by wrapping itself in its own local session, written back on Done. Save posts the full
draft through `frappe.desk.form.save.savedocs` (action Save, or Update for
allow_on_submit edits on submitted docs); the draft's `modified` token is the optimistic
lock, and a `TimestampMismatchError` (detected via `exc_type`) swaps the edit bar for a
reload banner — draft lost in v1, as designed. Attach fields upload through the gate and
store the returned `file_url`. Deferred: client-side mandatory validation (the server
reports it inline), Time as a plain text field, and HTML/markdown fields editing as
plain text.

*Editing lines in the grid (Nov 2026):* in an edit session a child table edits in place,
as Desk's grid does, and the row sheet is no longer on the way to adding a line.
Tapping a line makes it the active one — one at a time — and its columns turn into
compact editors (`InlineCellEditor`: text, numbers, link type-ahead with the suggestions
opening inside the cell, a menu for Select, a checkbox, a date); read-only columns, and
the fieldtypes with no grid editor (rich text, code, attachments), stay as display. Add
Row sits under the lines and appends one that is editable at once. Return and Tab walk
the cells and run on past the end of a line: to the next line, or to a new one after
the last (Desk's Tab); Shift-Tab goes back, ↑/↓ keep the column and change the line,
and on iOS the keyboard carries the same steps, since its number pads have no Return.
(Only a phone gets the number pads. On an iPad a numeric cell asks for the ordinary
keyboard's numbers plane: for the number-pad types iPadOS floats a pad over the grid
once a hardware keyboard is attached, covering the lines above and taking the next tap.)
Return on a last line still blank ends the entry instead. Every cell edit writes
through to the parent draft, the row's own `EditSession` supplying the editability
rules; `amount = qty × rate` follows as either factor changes. The pencil still opens
the full row for everything the grid doesn't show.

Three Desk rules came with it. A line added and left blank is dropped at save
(`DocTypeMeta.removingEmptyRows`, Desk's `remove_empty_rows`: every `in_list_view`
field falsy), in the form as well as in what is sent. Lines can be added or deleted
only where the table itself is writable (`EditSession.allowsRowChanges`: not
read-only, and `allow_on_submit` on a submitted document). And a line added in this
edit is a draft whatever its parent's docstatus, so its cells are editable.

*Item details on pick (Nov 2026):* picking an item on a transaction line fills the line
at once, as in Desk: name, UOM, a quantity of one, list price, accounts and whatever else
`erpnext.stock.get_item_details.get_item_details` answers (`ItemDetails` in the kit, a
new `ReadMethod`). It applies to ERPNext's own `sales_doctypes` and `purchase_doctypes`,
on a line whose `item_code` links to Item. The lookup runs when the item cell is left
holding a different item — not per keystroke, when the cell may hold half a code — from
the grid and from the row sheet alike (`EditSession.linkSettled`). The answer is laid
over the row's own fields only, and a field edited while it was on its way keeps the
edit. A lookup that fails says so under the table and leaves the line as typed, for
the server to judge on save.

This is the one relaxation of the server-computed fields rule. The server answers with
the ingredients of the rate rather than the rate, so the client derives it as Desk's
`apply_pricing_rule_on_item` does — list price, plus margin, less discount
(`ItemDetails.lineRate`) — and the server repeats the derivation on save. Taxes, free
items and totals stay the server's alone.

The call differs from Desk's in three ways. The document is not sent with it: the
request is a GET and has to fit a URL, so the transaction date travels in the pricing
context instead (as in ERPNext's own Material Request form), and rules that look across
the document's other lines — mixed-condition pricing rules, a rate locked to a source
order — take effect on save rather than on pick. No rate is ever sent, because the
server can record a sent rate as an Item Price (Frappe also rolls back whatever a GET
request changed). And the context goes under both of the parameter's names, `args`
(through v15) and `ctx` (after): Frappe hands a method only the parameters it declares.

The cells sit in the table's own horizontal scroll view, and neither SwiftUI's keyboard
avoidance nor `ScrollViewProxy.scrollTo` looks past that to the form's vertical one.
So the focused cell reports how far down the table it reaches (`InlineCellRevealKey`),
and the table scrolls the form (`formScroll` in the environment) to a marker it keeps
at that depth outside the horizontal scroller.

**W4 — Creation (M, after W3). *Shipped.*** New-document buttons on lists/workspaces; Quick
Entry sheets generated from the meta's quick-entry fields (Desk's own compact-create
pattern); full blank form from meta defaults; naming stays server-side. Amend lands here
(create the amended copy, open it as an editable draft).

*As built:* one creation sheet reusing the W3 edit machinery — an `EditSession` over a
draft seeded from convention-safe metadata defaults (literals, Today/Now; session
specials like `:Company` stay server-side and fill on insert). Quick Entry renders the
same generic form over a synthetic meta filtered to the mandatory +
`allow_in_quick_entry` fields, with Edit Full Form as the escape hatch; prompt-named
DocTypes get an ID field feeding `__newname`; creation posts through the existing
`frappe.client.insert`. The "+" lives on list toolbars (with the gate lock now available
there too), and Amend appears on cancelled documents, seeding the sheet with the
stripped draft copy carrying `amended_from` — nothing touches the server until Create.

**W5 — Settings & bulk (M). *Shipped.*** Persist list columns/sort back to List View
Settings and user settings; save filter presets (List Filter insert); bulk list operations
(assign/tag/submit/delete over selections). Email stays a `mailto:` hand-off with a Desk
link — no server write needed — unless full Communication authoring is ever wanted (L).

*As built:* an in-app sort change persists silently to the user's Desk `user_settings`
(merged over the existing blob so GridView survives — covered by a kit test); lists grow a
columns menu whose choice is local until "Save Columns to Server" writes Desk's own
`save_listview_settings`; the filter editor saves/deletes presets as List Filter documents
(visible in Desk too); bulk operations ride Desk's batched endpoints (`delete_items`,
`bulk_update.submit_cancel_action`, `assign_to.add_multiple`, `tag.add_tags`) over a
multi-select — native Table selection on macOS, a hand-drawn Select mode on iOS — with
submit/cancel/delete behind count-explicit confirmations; and the Email action is the
designed `mailto:` hand-off carrying the Desk link. Deferred: bulk assign to arbitrary
users (Assign to Me ships), permission-aware affordance hiding (the server stays the
enforcer; errors surface inline).

**Cross-cutting requirements:** two-step confirmations for destructive/irreversible ops
(submit, cancel, delete) under the single session lock; permission-aware affordances
(meta `permissions` + user roles readable — hide what the server would refuse, but the
server stays the enforcer); every mutation follows the shipped pattern — inline error,
refresh document on success.

### Engineering debt

- Meta cache is session-long: manual refresh (⌘R) should also bust it.
- Re-test the three beta-SDK landmines when release SDKs ship (report-grid
  `.refreshable`; Text beside menu Pickers; List rows morphing between NavigationLink and
  plain content keep the link's touch handling — worked around by `.id`-rebuilding the
  list on selection-mode changes); restore the iOS "Updated" stamp if fixed.
- UI smoke tests driving the TULA_ROUTE / TULA_AUTOOPEN_FILTER hooks.

### Explicitly deferred

Offline writes, permanently (§6); Desk print formats and custom client scripts;
WebKit-dependent rendering.
