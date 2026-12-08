import Foundation
import Synchronization
import Testing

@testable import ERPNextKit

struct ReportDecodingTests {
    @Test func profitAndLossFixtureDecodes() throws {
        let result = try ReportResult.decode(from: Data(DemoFixtures.profitAndLoss.utf8))
        #expect(result.columns.count == 6)
        #expect(result.columns.first?.fieldtype == .data)
        #expect(result.columns.last?.fieldtype == .currency)
        #expect(result.rows.count == 18)
        #expect(result.summary.count == 3)

        // Row 0 (Income) is a group row because row 1 is nested deeper.
        #expect(result.isGroupRow(at: 0))
        #expect(!result.isGroupRow(at: 2))

        // Spacer rows decode as blank.
        #expect(result.rows[6].isBlank)
        #expect(!result.rows[0].isBlank)

        // Quoted total labels are detected and stripped.
        let totalRow = result.rows[5]
        let label = try #require(totalRow.values["account"]?.stringValue)
        #expect(label.isQuotedTotalLabel)
        #expect(label.strippingTotalQuotes == "Total Income (Credit)")

        // Quarter totals sum to the year total on the profit row.
        let profit = result.rows[17]
        let quarters = ["mar_2025", "jun_2025", "sep_2025", "dec_2025"]
            .compactMap { profit.values[$0]?.doubleValue }
        #expect(quarters.reduce(0, +) == profit.values["total"]?.doubleValue)
    }

    @Test func cashFlowFixtureReconciles() throws {
        let flow = try ReportResult.decode(from: Data(DemoFixtures.cashFlow.utf8))
        let pnl = try ReportResult.decode(from: Data(DemoFixtures.profitAndLoss.utf8))
        let periods = ["mar_2025", "jun_2025", "sep_2025", "dec_2025", "total"]
        func row(_ label: String, in result: ReportResult) throws -> ReportRow {
            try #require(result.rows.first {
                ($0.values["section"] ?? $0.values["account"])?.stringValue == label
            })
        }
        func amounts(_ row: ReportRow) -> [Double] {
            periods.map { row.values[$0]?.doubleValue ?? 0 }
        }

        // Operations opens with the P&L's own profit row.
        #expect(
            amounts(try row("'Profit for the year'", in: flow))
                == amounts(try row("'Profit for the year'", in: pnl)))

        // Each footer is its section's sum, and Net Change in Cash theirs.
        let sections = [
            ("Cash Flow from Operations", "'Net Cash from Operations'"),
            ("Cash Flow from Investing", "'Net Cash from Investing'"),
            ("Cash Flow from Financing", "'Net Cash from Financing'"),
        ]
        var footers: [[Double]] = []
        for (header, footer) in sections {
            let lines = flow.rows.filter { $0.values["parent_section"]?.stringValue == header }
            #expect(!lines.isEmpty)
            let sum = lines.map(amounts).reduce(Array(repeating: 0, count: periods.count)) {
                zip($0, $1).map(+)
            }
            let total = amounts(try row(footer, in: flow))
            #expect(sum == total, "\(footer)")
            footers.append(total)
        }
        let net = footers.reduce(Array(repeating: 0, count: periods.count)) { zip($0, $1).map(+) }
        #expect(net == amounts(try row("'Net Change in Cash'", in: flow)))
        #expect(flow.summary.count == 4)
        #expect(flow.chart?.datasets.count == 3)
    }

    @Test func legacyStringColumnsAndArrayRows() throws {
        let payload = #"""
            {
              "message": {
                "columns": ["Account:Link/Account:200", "Posting Date:Date:100", "Debit:Currency:120"],
                "result": [
                  ["Sales - WPL", "2025-03-01", 1200.5],
                  ["Rent - WPL", "2025-03-02", 900]
                ]
              }
            }
            """#
        let result = try ReportResult.decode(from: Data(payload.utf8))
        #expect(result.columns.map(\.fieldname) == ["account", "posting_date", "debit"])
        #expect(result.columns[0].fieldtype == .link)
        #expect(result.columns[0].options == "Account")
        #expect(result.columns[0].width == 200)
        #expect(result.columns[1].fieldtype == .date)
        #expect(result.rows.count == 2)
        #expect(result.rows[0].values["account"]?.stringValue == "Sales - WPL")
        #expect(result.rows[1].values["debit"]?.doubleValue == 900)
    }
}

struct MetaTests {
    @Test func salesInvoiceBundleAndLayout() throws {
        let bundle = try MetaDecoder.bundle(from: Data(DemoFixtures.salesInvoiceMeta.utf8))
        #expect(bundle.metas.map(\.name) == ["Sales Invoice", "Sales Invoice Item"])

        // Desk per-user grid settings ride along in the same response.
        #expect(
            bundle.gridColumns["Sales Invoice Item"]?.map(\.fieldname) ==
            ["item_code", "qty", "amount"])
        #expect(bundle.listSortBy == "posting_date")
        #expect(bundle.listSortDescending == true)

        let meta = bundle.metas[0]
        #expect(meta.titleField == "customer_name")
        #expect(
            meta.listFields.map(\.fieldname) ==
            ["customer_name", "posting_date", "grand_total", "status"])

        let layout = FormLayout.parse(meta)
        #expect(layout.tabs.map(\.label) == ["Details", "More Info"])

        let details = layout.tabs[0]
        #expect(details.sections.count == 5)
        // The unlabeled continuation section merges into the Totals card at render.
        #expect(details.sections[4].label == nil)
        // First (implicit) section: three columns split by the two column breaks.
        #expect(details.sections[0].columns.count == 3)
        #expect(details.sections[0].columns[0].map(\.fieldname) == ["customer", "customer_name"])
        // Items section holds the scan-barcode affordance plus the child table.
        #expect(details.sections[1].label == "Items")
        #expect(details.sections[1].tables.map(\.fieldname) == ["items"])
        #expect(
            details.sections[1].columns.flatMap { $0 }.map(\.fieldname) == ["scan_barcode"])
        #expect(meta.field(named: "scan_barcode")?.isScanBarcodeField ?? false)

        // Child meta drives the child-table columns.
        #expect(
            bundle.metas[1].listFields.map(\.fieldname) ==
            ["item_code", "item_name", "qty", "rate", "amount"])
    }

    @Test func repeatedChildDoctypeCollapses() throws {
        // getdoctype appends one child meta per Table field, so two tables of
        // the same child DocType repeat it in `docs`.
        let json = """
            {"docs": [
              {"name": "Cost Pool", "fields": [
                {"fieldname": "debit_accounts", "fieldtype": "Table", "options": "Cost Pool Account"},
                {"fieldname": "credit_accounts", "fieldtype": "Table", "options": "Cost Pool Account"}]},
              {"name": "Cost Pool Account", "istable": 1, "fields": []},
              {"name": "Cost Pool Account", "istable": 1, "fields": []}
            ]}
            """
        let bundle = try MetaDecoder.bundle(from: Data(json.utf8))
        #expect(bundle.metas.map(\.name) == ["Cost Pool", "Cost Pool Account"])
        #expect(Array(bundle.childMetas.keys) == ["Cost Pool Account"])

        // Hand-built bundles may still repeat; the accessor must not trap.
        let repeated = MetaBundle(metas: bundle.metas + [bundle.metas[1]])
        #expect(repeated.childMetas.count == 1)
    }

    @Test func tableMultiSelectFlowsWithFields() throws {
        // Desk renders Table MultiSelect as a pill input among the fields,
        // keyed on the child DocType's first Link field.
        let json = """
            {"docs": [
              {"name": "Cost Pool", "fields": [
                {"fieldname": "title", "fieldtype": "Data", "label": "Title"},
                {"fieldname": "accounts", "fieldtype": "Table MultiSelect",
                 "label": "Accounts", "options": "Cost Pool Account"},
                {"fieldname": "lines", "fieldtype": "Table", "options": "Cost Pool Line"}]},
              {"name": "Cost Pool Account", "istable": 1, "fields": [
                {"fieldname": "note", "fieldtype": "Data"},
                {"fieldname": "account", "fieldtype": "Link", "options": "Account"}]},
              {"name": "Cost Pool Line", "istable": 1, "fields": []}
            ]}
            """
        let bundle = try MetaDecoder.bundle(from: Data(json.utf8))
        let section = FormLayout.parse(bundle.metas[0]).tabs[0].sections[0]
        #expect(section.columns.flatMap { $0 }.map(\.fieldname) == ["title", "accounts"])
        #expect(section.tables.map(\.fieldname) == ["lines"])
        #expect(
            bundle.childMetas["Cost Pool Account"]?.multiSelectLinkField?.fieldname == "account")
    }

    @Test func hiddenFieldsExcludedFromLayout() throws {
        let bundle = try MetaDecoder.bundle(from: Data(DemoFixtures.accountMeta.utf8))
        let layout = FormLayout.parse(bundle.metas[0])
        let fieldnames = layout.tabs.flatMap(\.sections).flatMap(\.columns).flatMap { $0 }
            .map(\.fieldname)
        #expect(!fieldnames.contains("lft"))
        #expect(fieldnames.contains("account_name"))
    }
}

struct NumberInputTests {
    @Test func groupingAndDecimalFollowTheLocale() {
        let us = Locale(identifier: "en_US")
        #expect(NumberInput.double(from: "100,000", locale: us) == 100_000)
        #expect(NumberInput.double(from: "1,442,593.4025", locale: us) == 1_442_593.4025)
        #expect(NumberInput.double(from: "$ 1,000.50", locale: us) == 1000.5)
        #expect(NumberInput.double(from: "-2.5", locale: us) == -2.5)
        #expect(NumberInput.double(from: "3.", locale: us) == 3)
        // In-progress typing keeps tracking the digits so far.
        #expect(NumberInput.double(from: "100,", locale: us) == 100)
        #expect(NumberInput.double(from: "", locale: us) == nil)
        #expect(NumberInput.double(from: "-", locale: us) == nil)

        let de = Locale(identifier: "de_DE")
        #expect(NumberInput.double(from: "100.000", locale: de) == 100_000)
        #expect(NumberInput.double(from: "1.234,5", locale: de) == 1234.5)
    }

    @Test func integersRejectFractions() {
        let us = Locale(identifier: "en_US")
        #expect(NumberInput.int(from: "100,000", locale: us) == 100_000)
        #expect(NumberInput.int(from: "1.5", locale: us) == nil)
    }
}

struct EndpointTests {
    private let base = URL(string: "https://erp.example.com")!

    @Test func resourceListURL() throws {
        let endpoint = Endpoint.resourceList(
            doctype: "Fiscal Year",
            fields: ["name", "year_start_date"],
            filters: [ListFilter("disabled", "=", .int(0))],
            orderBy: "year_start_date desc", limitStart: 0, limitPageLength: 50)
        let url = try endpoint.url(relativeTo: base)
        #expect(url.path(percentEncoded: false) == "/api/resource/Fiscal Year")
        let query = try #require(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(
            query.first { $0.name == "filters" }?.value == #"[["disabled","=",0]]"#)
        #expect(
            query.first { $0.name == "fields" }?.value == #"["name","year_start_date"]"#)
    }

    @Test func methodURLAndBasePathPreserved() throws {
        let nestedBase = URL(string: "https://example.com/erp/")!
        let endpoint = Endpoint.method(.runQueryReport, parameters: ["report_name": "Balance Sheet"])
        let url = try endpoint.url(relativeTo: nestedBase)
        #expect(
            url.path(percentEncoded: false) == "/erp/api/method/frappe.desk.query_report.run")
        #expect(try #require(url.query(percentEncoded: false)).contains("Balance Sheet"))
    }
}

struct DependsOnTests {
    private func makeDoc(_ raw: [String: FrappeValue]) -> Document {
        Document(raw: raw)
    }

    @Test func evalExpressions() {
        let evaluator = DependsOnEvaluator(
            document: makeDoc([
                "is_return": .int(0), "status": .string("Paid"), "qty": .double(3),
            ]))
        #expect(!evaluator.isVisible("eval:doc.is_return"))
        #expect(evaluator.isVisible("eval:!doc.is_return"))
        #expect(evaluator.isVisible("eval:doc.status == \"Paid\""))
        #expect(!evaluator.isVisible("eval:doc.status != \"Paid\""))
        #expect(evaluator.isVisible("eval:doc.qty > 1 && !doc.is_return"))
        #expect(evaluator.isVisible("eval:in_list([\"Paid\", \"Unpaid\"], doc.status)"))
    }

    @Test func bareFieldnameAndDefaults() {
        let evaluator = DependsOnEvaluator(
            document: makeDoc(["customer": .string("Northwind"), "discount": .double(0)]))
        #expect(evaluator.isVisible("customer"))
        #expect(!evaluator.isVisible("discount"))
        #expect(!evaluator.isVisible("missing_field"))
        #expect(evaluator.isVisible(nil))
        #expect(evaluator.isVisible(""))
        // Unevaluable expressions fail open: show more, never less.
        #expect(evaluator.isVisible("eval:frappe.boot.something.unknowable"))
        #expect(evaluator.isVisible("eval:))broken(("))
    }
}

struct HTMLTableTests {
    @Test func parsesDemoTaxBreakup() throws {
        let invoice = try Document.list(from: Data(DemoFixtures.salesInvoiceDocs.utf8))[0]
        let html = try #require(invoice["other_charges_calculation"]?.stringValue)
        let table = try #require(HTMLTable.firstTable(in: html))
        #expect(table.headers == ["Item", "Taxable Amount", "Shipping & Handling"])
        #expect(table.rows.count == 3)
        #expect(table.rows[0] == ["WT-1000", "$ 7,400.00", "(5.0%) $ 370.00"])
        #expect(!table.columnIsNumeric(0))
        #expect(table.columnIsNumeric(1))
        #expect(table.columnIsNumeric(2))
    }

    @Test func nonTableHTMLReturnsNil() {
        #expect(HTMLTable.firstTable(in: "<p>Just a note</p>") == nil)
        #expect(HTMLTable.firstTable(in: "plain text") == nil)
    }
}

struct ListViewSettingsTests {
    @Test func parsesFieldsJSON() {
        let doc = Document(raw: [
            "name": .string("Sales Invoice"),
            "fields": .string(
                #"[{"fieldname":"status","label":"Status"},{"fieldname":"grand_total"}]"#),
        ])
        #expect(
            LiveDataSource.columns(fromListViewSettings: doc) == ["status", "grand_total"])

        let empty = Document(raw: ["fields": .string("[]")])
        #expect(LiveDataSource.columns(fromListViewSettings: empty) == nil)
    }
}

struct DeskURLTests {
    private let base = URL(string: "https://erp.example.com")!

    @Test func deskURLs() {
        #expect(DeskURL.slug("Sales Invoice") == "sales-invoice")
        #expect(
            DeskURL.list(base: base, doctype: "Sales Invoice").absoluteString ==
            "https://erp.example.com/app/sales-invoice")
        #expect(
            DeskURL.document(base: base, doctype: "Sales Invoice", name: "ACC-SINV-2025-00042")
                .absoluteString ==
            "https://erp.example.com/app/sales-invoice/ACC-SINV-2025-00042")
        #expect(
            DeskURL.queryReport(base: base, reportName: "Profit and Loss Statement")
                .absoluteString ==
            "https://erp.example.com/app/query-report/Profit%20and%20Loss%20Statement")
    }

    @Test func queryReportCarriesFilters() {
        // Desk's own bookmark shape: sorted keys, MultiSelectList arrays as
        // JSON, checks as 1/0 (an explicit 0 kept), empty values dropped.
        let url = DeskURL.queryReport(
            base: base, reportName: "General Ledger",
            filters: [
                "company": .string("Acme & Co"),
                "from_date": .string("2026-01-01"),
                "account": .array([.string("1100 - Cash + Bank - AC")]),
                "include_default_book_entries": .int(0),
                "project": .array([]),
                "finance_book": .string(""),
                "party": .null,
            ])
        #expect(
            url.absoluteString ==
            "https://erp.example.com/app/query-report/General%20Ledger"
                + "?account=%5B%221100%20-%20Cash%20%2B%20Bank%20-%20AC%22%5D"
                + "&company=Acme%20%26%20Co&from_date=2026-01-01"
                + "&include_default_book_entries=0")
        // URLSearchParams (Desk's reader) sees the original values.
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(
            items?.first { $0.name == "account" }?.value == #"["1100 - Cash + Bank - AC"]"#)
        #expect(items?.first { $0.name == "company" }?.value == "Acme & Co")

        #expect(
            DeskURL.queryReport(base: base, reportName: "Trial Balance", filters: [:])
                .absoluteString ==
            "https://erp.example.com/app/query-report/Trial%20Balance")
    }

    @Test func listCarriesFilters() {
        // Desk's list URL shape: equality bare, other operators as
        // ["op",value], a field repeated per condition, in filter order.
        let url = DeskURL.list(
            base: base, doctype: "Sales Invoice",
            filters: [
                ListFilter("customer", "=", .string("Acme & Co")),
                ListFilter("posting_date", ">=", .string("2026-01-01")),
                ListFilter("posting_date", "<=", .string("2026-03-31")),
                ListFilter("status", "in", .array([.string("Paid"), .string("Overdue")])),
                ListFilter("remarks", "=", .string("[draft]")),
            ])
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(url.path() == "/app/sales-invoice")
        #expect(items.map(\.name) == [
            "customer", "posting_date", "posting_date", "status", "remarks",
        ])
        #expect(items.map(\.value) == [
            "Acme & Co", #"[">=","2026-01-01"]"#, #"["<=","2026-03-31"]"#,
            #"["in",["Paid","Overdue"]]"#, #"["=","[draft]"]"#,
        ])
        #expect(!url.absoluteString.contains("+"))

        #expect(
            DeskURL.tree(base: base, doctype: "Account", filters: ["company": "Acme & Co"])
                .absoluteString ==
            "https://erp.example.com/app/account/view/tree?company=Acme%20%26%20Co")
        #expect(
            DeskURL.tree(base: base, doctype: "Account").absoluteString ==
            "https://erp.example.com/app/account/view/tree")

        // No filters: Desk clears the ones it remembered for this list.
        #expect(
            DeskURL.list(base: base, doctype: "Sales Invoice", filters: []).absoluteString ==
            "https://erp.example.com/app/sales-invoice?reset_filters=1")
    }

    @Test func nameNeedingEncoding() {
        // Account names routinely contain spaces and can contain slashes;
        // both must stay inside one path component.
        let url = DeskURL.document(base: base, doctype: "Account", name: "Repairs / Maintenance - TL")
        #expect(
            url.absoluteString ==
            "https://erp.example.com/app/account/Repairs%20%2F%20Maintenance%20-%20TL")
    }
}

struct FrappeValueTests {
    @Test func boolCoercions() {
        #expect(FrappeValue.int(1).boolValue == true)
        #expect(FrappeValue.int(0).boolValue == false)
        #expect(FrappeValue.string("1").boolValue == true)
        #expect(FrappeValue.bool(true).boolValue == true)
        #expect(FrappeValue.null.boolValue == nil)
    }

    @Test func numericCoercions() {
        #expect(FrappeValue.int(7).doubleValue == 7)
        #expect(FrappeValue.double(7.5).intValue == 7)
        #expect(FrappeValue.string("7.5").doubleValue == 7.5)
    }
}

struct ChangeProbeTests {
    /// A source whose list endpoint returns a single `modified` row, as the
    /// live probe query would.
    private struct StubSource: DataSource {
        var displayName: String { "stub" }
        func ping() async throws {}
        func companies() async throws -> [Company] { [] }
        func fiscalYears() async throws -> [FiscalYear] { [] }
        func runReport(_ name: String, filters: [String: FrappeValue]) async throws
            -> ReportResult {
            throw ERPNextError(message: "unused")
        }
        func metaBundle(for doctype: String) async throws -> MetaBundle { MetaBundle(metas: []) }
        func list(
            _ doctype: String, fields: [String], filters: [ListFilter],
            orderBy: String?, limitStart: Int, limitPageLength: Int
        ) async throws -> [Document] {
            #expect(fields == ["modified"])
            #expect(orderBy == "modified desc")
            #expect(limitPageLength == 1)
            return [Document(raw: ["modified": .string("2026-08-24 10:15:03.120943")])]
        }
        func document(_ doctype: String, name: String) async throws -> Document {
            throw ERPNextError(message: "unused")
        }
    }

    @Test func probeReturnsLatestModified() async throws {
        let signal = try await StubSource().latestModified("GL Entry")
        #expect(signal == "2026-08-24 10:15:03.120943")
    }

    @Test func demoHasNoChangeSignal() async throws {
        // Demo fixtures never change; the probe must return nil so screens
        // don't churn.
        let signal = try await DemoDataSource().latestModified("GL Entry")
        #expect(signal == nil)
    }
}

struct QuickFilterTests {
    @Test func standardFilterFieldsFromMeta() throws {
        let invoiceMeta = try MetaDecoder.bundle(from: Data(DemoFixtures.salesInvoiceMeta.utf8)).metas[0]
        #expect(
            invoiceMeta.standardFilterFields.map(\.fieldname) == ["customer", "status"])

        let accountMeta = try MetaDecoder.bundle(from: Data(DemoFixtures.accountMeta.utf8)).metas[0]
        #expect(accountMeta.standardFilterFields.map(\.fieldname) == ["root_type"])
    }

    @Test func demoAppliesEqualityAndLikeFilters() async throws {
        let demo = DemoDataSource()
        let paid = try await demo.list(
            "Sales Invoice", fields: [], filters: [ListFilter("status", "=", .string("Paid"))],
            orderBy: nil, limitStart: 0, limitPageLength: 50)
        #expect(paid.count == 2)

        let northwindPaid = try await demo.list(
            "Sales Invoice", fields: [],
            filters: [
                ListFilter("status", "=", .string("Paid")),
                ListFilter("customer", "=", .string("Northwind Research")),
            ],
            orderBy: nil, limitStart: 0, limitPageLength: 50)
        #expect(northwindPaid.map(\.name) == ["ACC-SINV-2025-00042"])

        let grant = try await demo.list(
            "Sales Invoice", fields: [],
            filters: [ListFilter("customer_name", "like", .string("%grant%"))],
            orderBy: nil, limitStart: 0, limitPageLength: 50)
        #expect(grant.count == 1)
    }

    @Test func demoSearchLink() async throws {
        let demo = DemoDataSource()
        let all = try await demo.searchLink(doctype: "Customer", query: "")
        #expect(all.count == 3)
        let north = try await demo.searchLink(doctype: "Customer", query: "north")
        #expect(north.map(\.value) == ["Northwind Research"])
    }

    /// Regression: the app always calls through `any DataSource`. When
    /// searchLink was extension-only, this dispatched to the empty default
    /// and autocomplete silently returned nothing everywhere.
    @Test func searchLinkDispatchesThroughExistential() async throws {
        let source: any DataSource = DemoDataSource()
        let results = try await source.searchLink(doctype: "Customer", query: "")
        #expect(results.count == 3)
    }
}

struct ReportFilterParserTests {
    /// Shaped like a real ERPNext report script: computed date defaults,
    /// session-company default, select options as newline string, a
    /// function-valued key, reqd/hidden flags.
    private let script = #"""
        frappe.query_reports["Accounts Receivable Summary"] = {
            "filters": [
                {
                    "fieldname": "company",
                    "label": __("Company"),
                    "fieldtype": "Link",
                    "options": "Company",
                    "default": frappe.defaults.get_user_default("Company"),
                    "reqd": 1
                },
                {
                    "fieldname": "report_date",
                    "label": __("Posting Date"),
                    "fieldtype": "Date",
                    "default": frappe.datetime.get_today()
                },
                {
                    "fieldname": "ageing_based_on",
                    "label": __("Ageing Based On"),
                    "fieldtype": "Select",
                    "options": "Posting Date\nDue Date",
                    "default": "Due Date"
                },
                {
                    "fieldname": "customer",
                    "label": __("Customer"),
                    "fieldtype": "Link",
                    "options": "Customer",
                    "get_query": function() { return { filters: { disabled: 0 } }; }
                },
                {
                    "fieldname": "show_future_payments",
                    "label": __("Show Future Payments"),
                    "fieldtype": "Check"
                },
                {
                    "fieldname": "party_hidden",
                    "fieldtype": "Data",
                    "hidden": 1
                }
            ]
        };
        """#

    @Test func parsesRealisticScript() throws {
        let defs = try #require(
            ReportFilterParser.definitions(
                reportName: "Accounts Receivable Summary", script: script,
                defaultCompany: "Wind Power LLC"))
        #expect(defs.count == 6)

        let company = defs[0]
        #expect(company.fieldtype == .link)
        #expect(company.options == "Company")
        #expect(company.defaultValue == "Wind Power LLC")
        #expect(company.required)

        let date = defs[1]
        #expect(date.fieldtype == .date)
        // Computed default resolves to a real yyyy-MM-dd date.
        #expect(date.defaultValue != nil)
        #expect(date.defaultValue?.count == 10)

        let ageing = defs[2]
        #expect(ageing.selectOptions == ["Posting Date", "Due Date"])
        #expect(ageing.defaultValue == "Due Date")

        #expect(defs[3].options == "Customer")
        #expect(defs[4].fieldtype == .check)
        #expect(defs[5].hidden)
    }

    @Test func brokenScriptFailsOpen() {
        #expect(ReportFilterParser.definitions(
                reportName: "X", script: "this is (((not js") == nil)
        #expect(ReportFilterParser.definitions(
                reportName: "X", script: "frappe.query_reports[\"Y\"] = {};") == nil)
    }
}

struct SortCountAndSnapshotTests {
    @Test func demoSortAndCount() async throws {
        let demo = DemoDataSource()
        let ascending = try await demo.list(
            "Sales Invoice", fields: [], filters: [], orderBy: "posting_date asc",
            limitStart: 0, limitPageLength: 50)
        #expect(ascending.first?.name == "ACC-SINV-2025-00039")
        let descending = try await demo.list(
            "Sales Invoice", fields: [], filters: [], orderBy: "grand_total desc",
            limitStart: 0, limitPageLength: 50)
        #expect(descending.first?.name == "ACC-SINV-2025-00040")

        let total = try await demo.count("Sales Invoice", filters: [])
        #expect(total == 5)
        let paid = try await demo.count(
            "Sales Invoice", filters: [ListFilter("status", "=", .string("Paid"))])
        #expect(paid == 2)
    }

    @Test func reportResultCodableRoundTrip() throws {
        let original = try ReportResult.decode(from: Data(DemoFixtures.profitAndLoss.utf8))
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ReportResult.self, from: encoded)
        #expect(decoded == original)
    }

    @Test func chartDecodes() throws {
        let result = try ReportResult.decode(from: Data(DemoFixtures.profitAndLoss.utf8))
        let chart = try #require(result.chart)
        #expect(chart.type == "bar")
        #expect(chart.labels.count == 4)
        #expect(chart.datasets.map(\.name) == ["Income", "Expense"])
        #expect(chart.datasets[0].values[3] == 268790.0)
    }

    @Test func demoGlobalSearch() async throws {
        let demo = DemoDataSource()
        let hits = try await demo.globalSearch(query: "northwind")
        #expect(hits.count == 2)
        #expect(hits.first?.doctype == "Sales Invoice")
        let accounts = try await demo.globalSearch(query: "rent")
        #expect(accounts.map(\.name) == ["Rent - WPL"])
        let empty = try await demo.globalSearch(query: "")
        #expect(empty.isEmpty)
    }

    @Test func demoReportsCatalog() async throws {
        let reports = try await DemoDataSource().reports()
        #expect(reports.count == 5)
        #expect(reports.first?.module == "Accounts")
    }
}

struct WriteClientTests {
    @Test func openCountParsingBothDialects() throws {
        let modern = """
            {"message": {"count": {
              "external_links_found": [
                {"doctype": "Purchase Order", "count": 37, "open_count": 13},
                {"doctype": "Supplier Quotation", "count": 28, "open_count": 0},
                {"doctype": "Stock Entry", "count": "?", "open_count": 0}
              ],
              "internal_links_found": [
                {"doctype": "Sales Order", "open_count": 0, "count": 2,
                 "names": ["SO-1", "SO-2"]}
              ]}}}
            """
        let counts = try #require(LiveDataSource.parseOpenCounts(Data(modern.utf8)))
        #expect(counts["Purchase Order"] == LinkCount(total: 37, open: 13))
        #expect(counts["Supplier Quotation"] == LinkCount(total: 28, open: 0))
        // "?" (statement timeout) parses as no total rather than zero.
        #expect(counts["Stock Entry"] == LinkCount(total: nil, open: 0))
        #expect(
            counts["Sales Order"] ==
            LinkCount(total: 2, open: 0, names: ["SO-1", "SO-2"]))

        let legacy = """
            {"message": {"count": [
              {"name": "Payment Entry", "count": 2, "open_count": 1}]}}
            """
        let legacyCounts = try #require(LiveDataSource.parseOpenCounts(Data(legacy.utf8)))
        #expect(legacyCounts["Payment Entry"] == LinkCount(total: 2, open: 1))
    }

    @Test func dashboardSpecParsing() throws {
        let bundle = try MetaDecoder.bundle(from: Data(DemoFixtures.salesInvoiceMeta.utf8))
        let spec = try #require(bundle.metas.first?.dashboard)
        #expect(spec.transactions.map(\.label) == ["Payment", "Reference", "Returns"])
        #expect(spec.transactions[0].doctypes == ["Payment Entry", "Journal Entry"])
        // Non-standard fieldname override wins over the default fieldname.
        #expect(
            spec.filters(linking: "Payment Entry", to: "SI-1") ==
            ["reference_name": "SI-1"])
        #expect(
            spec.filters(linking: "Sales Invoice", to: "SI-1") == ["return_against": "SI-1"])
        // Internal links produce no list filters — their names come from the doc.
        #expect(spec.filters(linking: "Sales Order", to: "SI-1") == nil)
        #expect(spec.internalLinks["Sales Order"] == ["items", "sales_order"])

        // Dynamic links add the party_type-style second filter.
        let supplierDashboard = """
            {"fieldname": "supplier",
             "non_standard_fieldnames": {"Payment Entry": "party"},
             "dynamic_links": {"party": ["Supplier", "party_type"]},
             "transactions": [{"label": "Payments", "items": ["Payment Entry"]}]}
            """
        let party = DashboardSpec(raw: try FrappeValue.decode(from: Data(supplierDashboard.utf8)))
        #expect(
            party?.filters(linking: "Payment Entry", to: "ACME") ==
            ["party": "ACME", "party_type": "Supplier"])

        // Report groups alone make a dashboard; each opens with the document
        // as the dashboard's fieldname (or the report's override).
        let proposalDashboard = """
            {"fieldname": "proposal", "transactions": [],
             "non_standard_fieldnames": {"Other Report": "icp"},
             "reports": [{"label": "Schedules", "items": ["Incurred Cost Proposal Schedules"]}]}
            """
        let proposal = try #require(
            DashboardSpec(raw: try FrappeValue.decode(from: Data(proposalDashboard.utf8))))
        #expect(proposal.reports.map(\.label) == ["Schedules"])
        #expect(proposal.reports[0].doctypes == ["Incurred Cost Proposal Schedules"])
        #expect(proposal.reportFieldname(for: "Incurred Cost Proposal Schedules") == "proposal")
        #expect(proposal.reportFieldname(for: "Other Report") == "icp")
    }

    @Test func userSettingsSortMerge() throws {
        let existing = #"{"GridView": {"Sales Invoice Item": [{"fieldname": "item_code"}]}, "List": {"sort_by": "modified", "sort_order": "desc"}}"#
        let merged = WriteSession.mergedListSort(
            into: existing, sortBy: "posting_date", descending: false)
        // The GridView blob survives the sort write untouched.
        #expect(merged["GridView"]?.objectValue?["Sales Invoice Item"] != nil)
        #expect(
            merged["List"]?.objectValue?["sort_by"]?.stringValue == "posting_date")
        #expect(merged["List"]?.objectValue?["sort_order"]?.stringValue == "asc")
        // No existing blob: a fresh settings object.
        let fresh = WriteSession.mergedListSort(into: nil, sortBy: "name", descending: true)
        #expect(fresh["List"]?.objectValue?["sort_order"]?.stringValue == "desc")
    }

    @Test func bulkParameterShaping() throws {
        #expect(
            WriteSession.jsonList(["ACC-SINV-2025-00042", "ACC-SINV-2025-00041"]) ==
            #"["ACC-SINV-2025-00042","ACC-SINV-2025-00041"]"#)
        #expect(WriteSession.jsonList([]) == "[]")
    }

    @Test func amendSeed() throws {
        let doc = try Document.list(from: Data(DemoFixtures.salesInvoiceDocs.utf8))[0]
        let seed = WriteSession.draftCopy(
            of: doc.raw, doctype: "Sales Invoice", amendedFrom: doc.name)
        #expect(seed["amended_from"]?.stringValue == "ACC-SINV-2025-00042")
        #expect(seed["name"] == nil)
        #expect(seed["docstatus"] == nil)
        #expect(seed["doctype"]?.stringValue == "Sales Invoice")
    }

    @Test func duplicableRawStripsSystemFields() throws {
        let doc = try Document.list(from: Data(DemoFixtures.salesInvoiceDocs.utf8))[0]
        let copy = WriteSession.duplicableRaw(doc.raw, doctype: "Sales Invoice")
        #expect(copy["name"] == nil)
        #expect(copy["docstatus"] == nil)
        #expect(copy["_assign"] == nil)
        #expect(copy["doctype"]?.stringValue == "Sales Invoice")
        #expect(copy["customer"]?.stringValue == "Northwind Research")
        let items = try #require(copy["items"]?.arrayValue)
        #expect(items.count == 3)
        #expect(items[0].objectValue?["name"] == nil)
        #expect(items[0].objectValue?["item_code"]?.stringValue == "WT-1000")
    }


    @Test func multipartBodyShape() {
        let body = WriteClient.multipartBody(
            boundary: "B", fileName: "a b.pdf", fileData: Data("XYZ".utf8),
            fields: ["doctype": "Sales Invoice", "docname": "SINV-1", "is_private": "1"])
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("--B\r\nContent-Disposition: form-data; name=\"doctype\"\r\n\r\nSales Invoice\r\n"))
        #expect(text.contains("name=\"file\"; filename=\"a b.pdf\""))
        #expect(text.contains("XYZ\r\n--B--\r\n"))
        #expect(text.hasSuffix("--B--\r\n"))
    }
}

struct DemoDataSourceTests {
    @Test func demoServesEveryFixtureThroughTheLivePipeline() async throws {
        let demo = DemoDataSource()
        _ = try await demo.companies()
        _ = try await demo.fiscalYears()
        let pnl = try await demo.runReport(
            StandardReports.profitAndLoss.name,
            filters: StandardReports.profitAndLoss.filters(for: FinancialFilterState()))
        #expect(!pnl.rows.isEmpty)
        _ = try await demo.runReport(StandardReports.balanceSheet.name, filters: [:])
        _ = try await demo.metaBundle(for: "Account")
        _ = try await demo.metaBundle(for: "Sales Invoice")

        let invoices = try await demo.list(
            "Sales Invoice", fields: [], filters: [], orderBy: nil, limitStart: 0,
            limitPageLength: 20)
        #expect(invoices.count == 5)

        let invoice = try await demo.document("Sales Invoice", name: "ACC-SINV-2025-00042")
        let meta = try await demo.metaBundle(for: "Sales Invoice").metas[0]
        let itemsField = try #require(meta.field(named: "items"))
        #expect(invoice.childRows(for: itemsField).count == 3)
    }
}

struct FinancialPeriodsTests {
    @Test func quarterlyCalendarYear() {
        let periods = FinancialPeriods.periods(
            spanStart: "2025-01-01", spanEnd: "2025-12-31",
            periodicity: .quarterly, alignsFirstPeriodToMonth: false)
        #expect(periods.map(\.key) == ["mar_2025", "jun_2025", "sep_2025", "dec_2025"])
        #expect(periods.first?.fromDate == "2025-01-01")
        #expect(periods.first?.toDate == "2025-03-31")
        #expect(periods.last?.fromDate == "2025-10-01")
        #expect(periods.last?.toDate == "2025-12-31")
    }

    @Test func monthlyOffsetFiscalYear() {
        // An Apr–Mar fiscal year: keys cross the calendar-year boundary.
        let periods = FinancialPeriods.periods(
            spanStart: "2025-04-01", spanEnd: "2026-03-31",
            periodicity: .monthly, alignsFirstPeriodToMonth: false)
        #expect(periods.count == 12)
        #expect(periods.first?.key == "apr_2025")
        #expect(periods.last?.key == "mar_2026")
        #expect(periods[9].fromDate == "2026-01-01")
        #expect(periods[9].toDate == "2026-01-31")
    }

    @Test func dateRangeFirstPeriodEndsAtMonthBoundary() {
        // Server: the first Date Range period runs from the raw start date to
        // add_months(get_first_day(start), n) - 1 day.
        let monthly = FinancialPeriods.periods(
            spanStart: "2025-01-15", spanEnd: "2025-04-30",
            periodicity: .monthly, alignsFirstPeriodToMonth: true)
        #expect(monthly.map(\.key) == ["jan_2025", "feb_2025", "mar_2025", "apr_2025"])
        #expect(monthly.first?.fromDate == "2025-01-15")
        #expect(monthly.first?.toDate == "2025-01-31")
        #expect(monthly[1].fromDate == "2025-02-01")

        let quarterly = FinancialPeriods.periods(
            spanStart: "2025-01-15", spanEnd: "2025-04-30",
            periodicity: .quarterly, alignsFirstPeriodToMonth: true)
        #expect(quarterly.map(\.key) == ["mar_2025", "apr_2025"])
        #expect(quarterly[1].fromDate == "2025-04-01")
        #expect(quarterly[1].toDate == "2025-04-30")
    }

    @Test func finalPeriodClampsToSpanEnd() {
        // Yearly periodicity over a 15-month span: the second "year" is the
        // 3-month remainder, exactly as the server clamps it.
        let periods = FinancialPeriods.periods(
            spanStart: "2025-01-01", spanEnd: "2026-03-31",
            periodicity: .yearly, alignsFirstPeriodToMonth: false)
        #expect(periods.map(\.key) == ["dec_2025", "mar_2026"])
        #expect(periods.last?.fromDate == "2026-01-01")
        #expect(periods.last?.toDate == "2026-03-31")
    }

    @Test func degenerateSpansAreEmpty() {
        #expect(
            FinancialPeriods.periods(
                spanStart: "2025-06-30", spanEnd: "2025-01-01",
                periodicity: .monthly, alignsFirstPeriodToMonth: false
            ).isEmpty)
        #expect(
            FinancialPeriods.periods(
                spanStart: "garbage", spanEnd: "2025-01-01",
                periodicity: .monthly, alignsFirstPeriodToMonth: false
            ).isEmpty)
    }
}

struct GeneralLedgerFilterStateTests {
    @Test func routeOptionsRoundTrip() {
        let state = GeneralLedgerFilterState(
            fromDate: "2025-10-01", toDate: "2025-12-31", account: "Marketing - WPL",
            project: "Turbine Retrofit", costCenter: "Main - WPL",
            financeBook: "Consolidated", presentationCurrency: "EUR",
            includeDefaultBookEntries: false)
        #expect(GeneralLedgerFilterState(routeOptions: state.routeOptions) == state)
        #expect(GeneralLedgerFilterState(routeOptions: [:]) == GeneralLedgerFilterState())

        // Several accounts/projects: the first is the edited one, the rest
        // ride along and round-trip as one MultiSelectList each.
        let wide = GeneralLedgerFilterState(
            account: "5000 - Direct Costs - TL", project: "P1",
            additionalAccounts: ["5100 - Other - TL"], additionalProjects: ["P2", "P3"])
        #expect(
            wide.routeOptions["account"] ==
            .array([.string("5000 - Direct Costs - TL"), .string("5100 - Other - TL")]))
        #expect(GeneralLedgerFilterState(routeOptions: wide.routeOptions) == wide)
        #expect(wide.hasAdvancedFilters)
        var filters: [String: FrappeValue] = [:]
        wide.apply(to: &filters)
        #expect(filters["project"] == .array([.string("P1"), .string("P2"), .string("P3")]))
    }

    @Test func applySendsDeskWireShapes() {
        var filters: [String: FrappeValue] = [
            "company": .string("Wind Power LLC"),
            "from_date": .string("2025-01-01"),
            "to_date": .string("2025-12-31"),
            "group_by": .string("Group by Voucher (Consolidated)"),
        ]
        var state = GeneralLedgerFilterState(account: "Marketing - WPL")
        state.fromDate = "2025-10-01"
        state.apply(to: &filters)

        // Explicit dates override the fiscal-year fallback; unset ones keep it.
        #expect(filters["from_date"] == .string("2025-10-01"))
        #expect(filters["to_date"] == .string("2025-12-31"))
        // Scoping filters travel as one-element MultiSelectList arrays.
        #expect(filters["account"] == .array([.string("Marketing - WPL")]))
        #expect(filters["project"] == nil)
        // Both grouping spellings: group_by (≤ v15) and categorize_by (v16).
        #expect(filters["group_by"] == .string("Group by Voucher (Consolidated)"))
        #expect(
            filters["categorize_by"] == .string("Categorize by Voucher (Consolidated)"))
        #expect(filters["include_default_book_entries"] == .int(1))
    }
}

struct ReportDrillRulesTests {
    private let numeric = ReportColumn(
        value: .object([
            "fieldname": .string("outstanding"), "label": .string("Outstanding Amount"),
            "fieldtype": .string("Currency"),
        ]), index: 1)!

    @Test func receivableSummaryDrillsToDetail() {
        let drill = ReportDrillRules.drill(
            report: "Accounts Receivable Summary",
            row: ["party": .string("Grant Plastics Ltd."), "outstanding": .double(1200)],
            column: numeric,
            filters: [
                "company": .string("Wind Power LLC"),
                "report_date": .string("2025-12-31"),
                "party_type": .string("Customer"),
                "cost_center": .array([.string("Main - WPL")]),
            ])
        #expect(drill?.report == "Accounts Receivable")
        #expect(drill?.options["party"] == .array([.string("Grant Plastics Ltd.")]))
        #expect(drill?.options["report_date"] == .string("2025-12-31"))
        #expect(drill?.options["cost_center"] == .array([.string("Main - WPL")]))

        // Text cells and total rows don't drill.
        #expect(ReportDrillRules.drill(
                report: "Accounts Receivable Summary",
                row: ["party": .string("Grant Plastics Ltd.")], column: nil, filters: [:]) == nil)
        #expect(ReportDrillRules.drill(
                report: "Accounts Receivable Summary",
                row: ["party": .string("'Total'")], column: numeric, filters: [:]) == nil)
    }

    @Test func stockBalanceDrillsToStockLedger() {
        let drill = ReportDrillRules.drill(
            report: "Stock Balance",
            row: [
                "item_code": .string("TURBINE-BLADE"),
                "warehouse": .string("Stores - WPL"),
                "bal_qty": .double(14),
            ],
            column: numeric,
            filters: [
                "company": .string("Wind Power LLC"),
                "from_date": .string("2025-01-01"), "to_date": .string("2025-12-31"),
            ])
        #expect(drill?.report == "Stock Ledger")
        #expect(drill?.options["item_code"] == .string("TURBINE-BLADE"))
        #expect(drill?.options["warehouse"] == .string("Stores - WPL"))
        #expect(drill?.options["from_date"] == .string("2025-01-01"))
    }

    @Test func trialBalanceForPartyDrillsToGL() {
        let drill = ReportDrillRules.drill(
            report: "Trial Balance for Party",
            row: ["party": .string("Northwind Research")],
            column: numeric,
            filters: [
                "company": .string("Wind Power LLC"),
                "from_date": .string("2025-01-01"), "to_date": .string("2025-12-31"),
                "party_type": .string("Customer"),
            ])
        #expect(drill?.report == "General Ledger")
        #expect(drill?.options["party"] == .array([.string("Northwind Research")]))
        #expect(drill?.options["party_type"] == .string("Customer"))
    }

    @Test func budgetVarianceActualColumnParsing() {
        // Offset fiscal year: Jan belongs to the FY's closing calendar year.
        let years = [FiscalYear(name: "2025-2026", startDate: "2025-04-01", endDate: "2026-03-31")]
        let actualJan = ReportColumn(
            value: .object([
                "fieldname": .string("actual_(jan)_2025_2026"),
                "label": .string("Actual (Jan) 2025-2026"),
                "fieldtype": .string("Float"),
            ]), index: 3)!
        let row: [String: FrappeValue] = [
            "budget_against": .string("Main - WPL"), "account": .string("Marketing - WPL"),
        ]
        let filters: [String: FrappeValue] = [
            "company": .string("Wind Power LLC"), "budget_against": .string("Cost Center"),
        ]
        let drill = ReportDrillRules.drill(
            report: "Budget Variance Report", row: row, column: actualJan,
            filters: filters, fiscalYears: years)
        #expect(drill?.report == "General Ledger")
        #expect(drill?.options["from_date"] == .string("2026-01-01"))
        #expect(drill?.options["to_date"] == .string("2026-01-31"))
        #expect(drill?.options["cost_center"] == .array([.string("Main - WPL")]))
        #expect(drill?.options["account"] == .array([.string("Marketing - WPL")]))

        // Quarterly suffix spans months; yearly has no suffix.
        #expect(
            ReportDrillRules.monthSpan("Oct-Dec", in: years[0])?.start == "2025-10-01")
        #expect(
            ReportDrillRules.monthSpan("Oct-Dec", in: years[0])?.end == "2025-12-31")
        let yearly = ReportColumn(
            value: .object([
                "fieldname": .string("actual_2025_2026"),
                "label": .string("Actual 2025-2026"),
                "fieldtype": .string("Float"),
            ]), index: 3)!
        let yearlyDrill = ReportDrillRules.drill(
            report: "Budget Variance Report", row: row, column: yearly,
            filters: filters, fiscalYears: years)
        #expect(yearlyDrill?.options["from_date"] == .string("2025-04-01"))
        #expect(yearlyDrill?.options["to_date"] == .string("2026-03-31"))

        // Budget columns never drill (not ledger-backed).
        let budget = ReportColumn(
            value: .object([
                "fieldname": .string("budget_(jan)_2025_2026"),
                "label": .string("Budget (Jan) 2025-2026"),
                "fieldtype": .string("Float"),
            ]), index: 2)!
        #expect(ReportDrillRules.drill(
                report: "Budget Variance Report", row: row, column: budget,
                filters: filters, fiscalYears: years) == nil)
    }

    @Test func categorizeByTravelsBothSpellings() {
        var filters: [String: FrappeValue] = [:]
        var state = GeneralLedgerFilterState()
        state.categorizeBy = "Account"
        state.apply(to: &filters)
        #expect(filters["group_by"] == .string("Group by Account"))
        #expect(filters["categorize_by"] == .string("Categorize by Account"))
    }

    @Test func multiSelectListFilterParses() throws {
        // frappe.provide leads Desk's heavier report scripts (Accounts
        // Receivable et al) — the stub must survive it.
        let script = #"""
            frappe.provide("erpnext.utils");
            frappe.query_reports["Party Demo"] = {
                filters: [
                    { fieldname: "company", fieldtype: "Link", options: "Company" },
                    { fieldname: "party", fieldtype: "MultiSelectList", options: "party_type" }
                ]
            };
            erpnext.utils.add_dimensions("Party Demo", 9);
            """#
        let definitions = try #require(
            ReportFilterParser.definitions(reportName: "Party Demo", script: script))
        #expect(definitions.count == 2)
        #expect(!definitions[0].isMultiSelect)
        #expect(definitions[1].isMultiSelect)
    }
}

struct ReportLinkTests {
    private func link(_ json: String) throws -> ReportLink? {
        ReportLink(value: try FrappeValue.decode(from: Data(json.utf8)))
    }

    @Test func fiveShapesDecode() throws {
        #expect(
            try link(#"{"doctype": "Account", "name": "7010 - O/H Rent - TL"}"#) ==
            .document(doctype: "Account", name: "7010 - O/H Rent - TL"))
        // List filters: bare values are equality, [op, value] carries its operator.
        #expect(
            try link(#"{"list": "Sales Invoice", "filters": {"project": "P1", "docstatus": 1, "posting_date": ["<=", "2025-12-31"]}}"#) ==
            .list(
                doctype: "Sales Invoice",
                filters: [
                    ListFilter("docstatus", "=", .int(1)),
                    ListFilter("posting_date", "<=", .string("2025-12-31")),
                    ListFilter("project", "=", .string("P1")),
                ]))
        #expect(
            try link(#"{"list": "Purchase Order", "filters": {"name": ["in", ["PO1", "PO2"]]}}"#) ==
            .list(doctype: "Purchase Order", filters: [ListFilter("name", "in", .array([.string("PO1"), .string("PO2")]))]))
        let ledger = try #require(
            try link(#"{"ledger": {"account": ["5000 - Direct Costs - TL"], "project": ["P1", "P2"], "from_date": "2025-01-01", "to_date": "2025-12-31"}}"#))
        guard case .ledger(let scope) = ledger else {
            Issue.record("not a ledger link")
            return
        }
        #expect(scope.accounts == ["5000 - Direct Costs - TL"])
        #expect(scope.projects == ["P1", "P2"])
        #expect(scope.filterState.account == "5000 - Direct Costs - TL")
        #expect(scope.filterState.additionalProjects == ["P2"])
        #expect(scope.filterState.toDate == "2025-12-31")
        // A bare string account is one entry.
        guard case .ledger(let single) = try #require(try link(#"{"ledger": {"account": "A", "project": "P"}}"#))
        else {
            Issue.record("not a ledger link")
            return
        }
        #expect(single.accounts == ["A"])
        #expect(single.projects == ["P"])
        #expect(
            try link(#"{"report": "Cost Allocation Validation", "filters": {"cost_pool": "Overhead", "only_violations": 0}}"#) ==
            .report(name: "Cost Allocation Validation", filters: ["cost_pool": .string("Overhead"), "only_violations": .int(0)]))
        #expect(
            try link(#"{"filters": {"schedule": "H · Direct Costs by Contract/Subcontract"}}"#) ==
            .filters(["schedule": .string("H · Direct Costs by Contract/Subcontract")]))
        #expect(try link(#"{"unknown": 1}"#) == nil)
        #expect(ReportLink(value: nil) == nil)
    }

    @Test func rowsCarryLinksAlignmentAndEmphasis() throws {
        let payload = """
            {"message": {
              "columns": [
                {"fieldname": "c0", "label": "Account", "fieldtype": "Data", "width": 360},
                {"fieldname": "c1", "label": "Claimed", "fieldtype": "Data", "width": 140, "align": "right"},
                {"fieldname": "c2", "label": "Base", "fieldtype": "Currency", "options": "currency"}],
              "result": [
                {"c0": "Overhead", "c1": "$ 1.00", "c2": 1, "indent": 0, "bold": 1,
                 "link_c0": {"doctype": "Cost Pool", "name": "Overhead"},
                 "link_c1": {"filters": {"schedule": "C · Overhead"}}},
                {"c0": "Rent", "c1": "$ 2.00", "c2": 2, "indent": 1}]}}
            """
        let result = try ReportResult.decode(from: Data(payload.utf8))
        #expect(result.columns[1].align == .right)
        #expect(result.columns[1].alignsTrailing)   // Data, but aligned right by the report
        #expect(result.columns[2].alignsTrailing)   // numeric fieldtype
        #expect(!result.columns[0].alignsTrailing)
        #expect(result.rows[0].isBold)
        #expect(!result.rows[1].isBold)
        #expect(
            result.rows[0].link(for: result.columns[0]) == .document(doctype: "Cost Pool", name: "Overhead"))
        #expect(result.rows[0].link(for: result.columns[1]) == .filters(["schedule": .string("C · Overhead")]))
        #expect(result.rows[1].link(for: result.columns[0]) == nil)
    }

    @Test func messageArrivesAsPlainText() throws {
        let payload = """
            {"message": {
              "columns": [{"fieldname": "c0", "label": "Account", "fieldtype": "Data"}],
              "result": [],
              "message": "<h4>Schedule C — Overhead</h4><br>Wind Power LLC · Fiscal Year Ending 12-31-2026<br><div class='text-warning'><b>Review</b><ul><li>Contract projects without a Contract Number: NPSL</li><li>Second &amp; last: Schedule I&apos;s</li></ul></div>"}}
            """
        let result = try ReportResult.decode(from: Data(payload.utf8))
        #expect(
            result.message ==
            "Schedule C — Overhead\nWind Power LLC · Fiscal Year Ending 12-31-2026\nReview\n• Contract projects without a Contract Number: NPSL\n• Second & last: Schedule I's")
        #expect(try ReportResult.decode(from: Data(#"{"message": {"columns": ["A"], "result": []}}"#.utf8)).message == nil)
    }
}

struct ReportFilterDefaultsTests {
    @Test func fiscalYearDefaultFollowsTheApp() throws {
        let script = #"""
            frappe.query_reports["Incurred Cost Proposal Schedules"] = {
                filters: [
                    {fieldname: "company", fieldtype: "Link", options: "Company",
                     default: frappe.defaults.get_user_default("Company")},
                    {fieldname: "fiscal_year", fieldtype: "Link", options: "Fiscal Year",
                     default: frappe.defaults.get_user_default("fiscal_year")},
                    {fieldname: "year2", fieldtype: "Link", options: "Fiscal Year",
                     default: frappe.sys_defaults.fiscal_year},
                ]
            };
            """#
        let definitions = try #require(
            ReportFilterParser.definitions(
                reportName: "Incurred Cost Proposal Schedules", script: script,
                defaultCompany: "Wind Power LLC", defaultFiscalYear: "2026"))
        #expect(definitions.map(\.defaultValue) == ["Wind Power LLC", "2026", "2026"])
        // Without one, the default stays unset rather than a bogus string.
        let bare = try #require(
            ReportFilterParser.definitions(
                reportName: "Incurred Cost Proposal Schedules", script: script, defaultCompany: nil))
        #expect(bare[1].defaultValue == nil)
    }
}

struct ChildRowTests {
    private func invoiceMetas() throws -> (parent: DocTypeMeta, children: [String: DocTypeMeta]) {
        let bundle = try MetaDecoder.bundle(from: Data(DemoFixtures.salesInvoiceMeta.utf8))
        return (try #require(bundle.metas.first), bundle.childMetas)
    }

    @Test func javaScriptTruthiness() {
        #expect(!FrappeValue.null.isTruthy)
        #expect(!FrappeValue.string("").isTruthy)
        #expect(!FrappeValue.int(0).isTruthy)
        #expect(!FrappeValue.double(0).isTruthy)
        #expect(!FrappeValue.bool(false).isTruthy)
        // A non-empty string is truthy whatever it says.
        #expect(FrappeValue.string("0").isTruthy)
        #expect(FrappeValue.double(0.5).isTruthy)
    }

    /// Desk's remove_empty_rows: a line whose list-view cells are all blank
    /// goes; one holding anything stays, wherever it sits in the table.
    @Test func emptyRowsAreDroppedOnSave() throws {
        let (parent, children) = try invoiceMetas()
        let draft: [String: FrappeValue] = [
            "customer": .string("Northwind Research"),
            "items": .array([
                .object(["doctype": .string("Sales Invoice Item")]),
                .object(["item_code": .string("WT-1000"), "qty": .double(2)]),
                .object(["item_code": .string(""), "qty": .double(0), "rate": .null]),
                .object(["qty": .double(1)]),
            ]),
        ]
        let cleaned = parent.removingEmptyRows(from: draft, childMetas: children)
        let items = try #require(cleaned["items"]?.arrayValue)
        #expect(items.count == 2)
        #expect(items[0].objectValue?["item_code"]?.stringValue == "WT-1000")
        #expect(items[1].objectValue?["qty"]?.doubleValue == 1)
        #expect(cleaned["customer"]?.stringValue == "Northwind Research")
    }

    /// With no list-view fields the rule has nothing to judge by, so every
    /// row survives; a table whose child meta is missing is left alone too.
    @Test func rowsSurviveWithoutListViewFields() throws {
        let parent = DocTypeMeta(raw: [
            "name": .string("Parent"),
            "fields": .array([
                .object([
                    "fieldname": .string("lines"), "fieldtype": .string("Table"),
                    "options": .string("Line"),
                ]),
                .object([
                    "fieldname": .string("extras"), "fieldtype": .string("Table"),
                    "options": .string("Unknown Child"),
                ]),
            ]),
        ])
        let line = DocTypeMeta(raw: [
            "name": .string("Line"),
            "fields": .array([
                .object(["fieldname": .string("note"), "fieldtype": .string("Data")])
            ]),
        ])
        let draft: [String: FrappeValue] = [
            "lines": .array([.object([:]), .object(["note": .string("x")])]),
            "extras": .array([.object([:])]),
        ]
        let cleaned = parent.removingEmptyRows(from: draft, childMetas: ["Line": line])
        #expect(cleaned["lines"]?.arrayValue?.count == 2)
        #expect(cleaned["extras"]?.arrayValue?.count == 1)
    }

    @Test func rowAmountFollowsQuantityAndRate() throws {
        let item = try #require(try invoiceMetas().children["Sales Invoice Item"])
        #expect(item.hasRowAmountConvention)
        let row = item.settingRowAmount(in: ["qty": .double(3), "rate": .double(95)])
        #expect(row["amount"]?.doubleValue == 285)
        // Until both factors exist the amount is the server's to fill.
        let partial = item.settingRowAmount(in: ["qty": .double(3)])
        #expect(partial["amount"] == nil)
    }

    @Test func demoItemsTypeAheadByCodeOrName() async throws {
        let demo = DemoDataSource()
        let all = try await demo.searchLink(doctype: "Item", query: "")
        #expect(all.count == 5)
        let turbines = try await demo.searchLink(doctype: "Item", query: "turbine")
        #expect(turbines.map(\.value) == ["WT-1000", "WT-2400"])
        #expect(turbines.first?.description == "Wind Turbine 1kW")
    }
}

struct ItemDetailsTests {
    private func lineMeta() throws -> DocTypeMeta {
        let bundle = try MetaDecoder.bundle(from: Data(DemoFixtures.salesInvoiceMeta.utf8))
        return try #require(bundle.childMetas["Sales Invoice Item"])
    }

    /// A line DocType with ERPNext's own pricing columns, which the demo
    /// fixture leaves out.
    private func pricedLineMeta() -> DocTypeMeta {
        func field(_ name: String, _ type: String, _ extra: [String: FrappeValue] = [:])
            -> FrappeValue {
            .object(
                ["fieldname": .string(name), "fieldtype": .string(type)]
                    .merging(extra) { $1 })
        }
        return DocTypeMeta(raw: [
            "name": .string("Sales Order Item"),
            "fields": .array([
                field("item_code", "Link", ["options": .string("Item")]),
                field("qty", "Float"),
                field("price_list_rate", "Currency"),
                field("discount_percentage", "Percent"),
                field("rate", "Currency", ["precision": .string("2")]),
                field("amount", "Currency"),
                field("item_tax_template", "Link"),
            ]),
        ])
    }

    @Test func onlyTransactionLinesAskTheServer() throws {
        let line = try lineMeta()
        #expect(ItemDetails.applies(parentDoctype: "Sales Invoice", childMeta: line))
        #expect(ItemDetails.applies(parentDoctype: "Purchase Order", childMeta: line))
        // Stock entries and BOMs have an item column and their own rules.
        #expect(!ItemDetails.applies(parentDoctype: "Stock Entry", childMeta: line))
        #expect(!ItemDetails.applies(parentDoctype: nil, childMeta: line))
        // An item_code that isn't a link to Item is something else.
        let other = DocTypeMeta(raw: [
            "name": .string("Line"),
            "fields": .array([
                .object(["fieldname": .string("item_code"), "fieldtype": .string("Data")])
            ]),
        ])
        #expect(!ItemDetails.applies(parentDoctype: "Sales Invoice", childMeta: other))
    }

    @Test func pricingContextCarriesWhatDeskSends() throws {
        let parent: [String: FrappeValue] = [
            "name": .string("ACC-SINV-2025-00042"), "company": .string("Wind Power LLC"),
            "customer": .string("Northwind Research"), "currency": .string("USD"),
            "selling_price_list": .string("Standard Selling"),
            "posting_date": .string("2025-07-18"), "is_pos": .int(0),
            "pos_profile": .string("Counter"), "update_stock": .int(1),
            "ignore_pricing_rule": .int(0), "project": .string("Rooftop"),
        ]
        let row: [String: FrappeValue] = [
            "name": .string("row2"), "item_code": .string("WT-2400"),
            "rate": .double(2400), "uom": .string("Box"), "conversion_factor": .double(12),
            "warehouse": .string("Stores - WPL"),
        ]
        let context = try #require(
            ItemDetails.arguments(
                parentDoctype: "Sales Invoice", parent: parent, row: row,
                childDoctype: "Sales Invoice Item"))

        #expect(context["item_code"] == .string("WT-2400"))
        #expect(context["doctype"] == .string("Sales Invoice"))
        #expect(context["name"] == .string("ACC-SINV-2025-00042"))
        #expect(context["child_doctype"] == .string("Sales Invoice Item"))
        #expect(context["child_docname"] == .string("row2"))
        #expect(context["customer"] == .string("Northwind Research"))
        #expect(context["price_list"] == .string("Standard Selling"))
        #expect(context["warehouse"] == .string("Stores - WPL"))
        #expect(context["project"] == .string("Rooftop"))
        #expect(context["update_stock"] == .int(1))
        // No quantity yet asks for one, as Desk does.
        #expect(context["qty"] == .int(1))
        // The document isn't sent, so its date travels in the context.
        #expect(context["transaction_date"] == .string("2025-07-18"))

        // A sent rate can be recorded as the item's price; the old item's
        // UOM must not outlive it; empty values and an unused POS profile
        // only lengthen the URL.
        for absent in [
            "rate", "net_rate", "uom", "conversion_factor", "is_pos", "pos_profile",
            "ignore_pricing_rule",
        ] {
            #expect(context[absent] == nil, "\(absent)")
        }

        // A line with no item has nothing to ask about.
        #expect(ItemDetails.arguments(
                parentDoctype: "Sales Invoice", parent: parent, row: ["qty": .double(2)],
                childDoctype: "Sales Invoice Item") == nil)
    }

    @Test func answerFillsTheLine() async throws {
        let line = try lineMeta()
        let asked: [String: FrappeValue] = [
            "doctype": .string("Sales Invoice Item"), "item_code": .string("wt-1000"),
        ]
        let context = try #require(
            ItemDetails.arguments(
                parentDoctype: "Sales Invoice", parent: [:], row: asked,
                childDoctype: "Sales Invoice Item"))
        let answer = try await DemoDataSource().itemDetails(context: context)
        let details = try #require(answer)
        let filled = ItemDetails.applying(details, to: asked, asked: asked, meta: line)

        // The item's own spelling of its code, its name and UOM…
        #expect(filled["item_code"] == .string("WT-1000"))
        #expect(filled["item_name"] == .string("Wind Turbine 1kW"))
        #expect(filled["uom"] == .string("Nos"))
        // …a quantity of one, the rate from the list price, and the amount.
        #expect(filled["qty"]?.doubleValue == 1)
        #expect(filled["rate"]?.doubleValue == 1850)
        #expect(filled["amount"]?.doubleValue == 1850)
        // The answer's working values are no column of this line.
        #expect(filled["price_list_rate"] == nil)
        #expect(filled["has_serial_no"] == nil)
        #expect(filled["doctype"] == .string("Sales Invoice Item"))
    }

    @Test func editsMadeWhileWaitingSurvive() async throws {
        let line = try lineMeta()
        let asked: [String: FrappeValue] = ["item_code": .string("MNT-KIT")]
        let answer = try await DemoDataSource().itemDetails(context: asked)
        let details = try #require(answer)

        // A quantity typed before the answer arrived stays, and the amount
        // is worked out from it.
        var typedQuantity = asked
        typedQuantity["qty"] = .double(10)
        let kept = ItemDetails.applying(details, to: typedQuantity, asked: asked, meta: line)
        #expect(kept["qty"]?.doubleValue == 10)
        #expect(kept["rate"]?.doubleValue == 95)
        #expect(kept["amount"]?.doubleValue == 950)

        // So does a rate.
        var typedRate = asked
        typedRate["rate"] = .double(80)
        let own = ItemDetails.applying(details, to: typedRate, asked: asked, meta: line)
        #expect(own["rate"]?.doubleValue == 80)
        #expect(own["amount"]?.doubleValue == 80)

        // Changing the item on a line that already had a rate takes the new
        // item's price, as in Desk.
        let swapped: [String: FrappeValue] = [
            "item_code": .string("MNT-KIT"), "item_name": .string("Wind Turbine 1kW"),
            "qty": .double(4), "rate": .double(1850), "amount": .double(7400),
        ]
        let repriced = ItemDetails.applying(
            details.merging(["qty": .double(4)]) { $1 }, to: swapped, asked: swapped,
            meta: line)
        #expect(repriced["item_name"] == .string("Mounting Kit"))
        #expect(repriced["rate"]?.doubleValue == 95)
        #expect(repriced["amount"]?.doubleValue == 380)
    }

    @Test func rateComesFromTheLinesOwnPricingColumns() throws {
        let line = pricedLineMeta()
        let asked: [String: FrappeValue] = [
            "item_code": .string("WT-1000"), "item_tax_template": .string("Old Template"),
        ]
        let details: [String: FrappeValue] = [
            "item_code": .string("WT-1000"), "qty": .double(2),
            "price_list_rate": .double(99.99), "discount_percentage": .double(12.5),
            "rate": .double(0), "amount": .double(0), "item_tax_template": .null,
        ]
        let filled = ItemDetails.applying(details, to: asked, asked: asked, meta: line)
        #expect(filled["price_list_rate"]?.doubleValue == 99.99)
        #expect(filled["discount_percentage"]?.doubleValue == 12.5)
        // 99.99 less 12.5%, to the rate field's two places.
        #expect(filled["rate"]?.doubleValue == 87.49)
        let amount = try #require(filled["amount"]?.doubleValue)
        #expect(abs(amount - 174.98) <= 1e-9)
        // What the new item doesn't have, the old item's value doesn't keep.
        #expect(filled["item_tax_template"] == .null)
    }

    @Test func lineRateFollowsDesk() {
        // List price alone.
        #expect(ItemDetails.lineRate(of: ["price_list_rate": .double(100)]) == 100)
        // Less a percentage discount — free of binary noise.
        #expect(
            ItemDetails.lineRate(of: [
                "price_list_rate": .double(100), "discount_percentage": .double(15),
            ]) == 85)
        // A percentage margin, then an amount margin with a discount amount.
        #expect(
            ItemDetails.lineRate(of: [
                "price_list_rate": .double(100), "margin_type": .string("Percentage"),
                "margin_rate_or_amount": .double(10),
            ]) == 110)
        #expect(
            ItemDetails.lineRate(of: [
                "price_list_rate": .double(100), "margin_type": .string("Amount"),
                "margin_rate_or_amount": .double(5), "discount_amount": .double(20),
                "discount_percentage": .double(50),
            ]) == 85)
        // No price found is a rate of zero, as in Desk.
        #expect(ItemDetails.lineRate(of: ["price_list_rate": .double(0)]) == 0)
        // With no list price at all, a rate the server sent stands.
        #expect(ItemDetails.lineRate(of: ["rate": .double(42)]) == 42)
        #expect(ItemDetails.lineRate(of: [:]) == nil)
    }

    @Test func unknownDemoItemIsAnError() async {
        do {
            _ = try await DemoDataSource().itemDetails(context: ["item_code": .string("NOPE")])
            Issue.record("an item that doesn't exist has no details")
        } catch {
            #expect(error.localizedDescription == "Item NOPE not found")
        }
    }

    @Test func liveRequestIsAGetNamingTheContextBothWays() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        StubServer.state.withLock {
            $0 = StubServer.State(reply: Data(
                #"{"message": {"item_name": "Wind Turbine 1kW", "price_list_rate": 1850.0}}"#.utf8))
        }
        let source = LiveDataSource(
            client: ReadOnlyClient(
                configuration: ServerConfiguration(
                    baseURL: try #require(URL(string: "https://erp.example.com")),
                    apiKey: "key", apiSecret: "secret"),
                session: URLSession(configuration: configuration)))

        let context: [String: FrappeValue] = [
            "item_code": .string("WT-1000"), "doctype": .string("Sales Invoice"),
        ]
        let answer = try await source.itemDetails(context: context)
        let details = try #require(answer)
        #expect(details["item_name"] == .string("Wind Turbine 1kW"))
        #expect(details["price_list_rate"]?.doubleValue == 1850)

        let request = try #require(StubServer.state.withLock { $0.lastRequest })
        #expect(request.httpMethod == "GET")
        let url = try #require(request.url)
        #expect(url.path == "/api/method/erpnext.stock.get_item_details.get_item_details")
        let query = try #require(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        // `args` is the parameter's name through v15, `ctx` after it.
        for name in ["args", "ctx"] {
            let json = try #require(query.first { $0.name == name }?.value, "\(name)")
            #expect(try FrappeValue.decode(from: Data(json.utf8)) == .object(context))
        }
        // The whole document never rides along.
        #expect(query.first { $0.name == "doc" } == nil)
    }
}

/// Answers every request of a URLSession it is installed in with `reply`.
/// Only one test installs it; the state sits behind a lock all the same,
/// because URLSession calls `startLoading` on its own queue.
private final class StubServer: URLProtocol {
    struct State {
        var reply = Data()
        var lastRequest: URLRequest?
    }

    static let state = Mutex(State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = Self.state.withLock { state in
            state.lastRequest = request
            return state.reply
        }
        if let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
