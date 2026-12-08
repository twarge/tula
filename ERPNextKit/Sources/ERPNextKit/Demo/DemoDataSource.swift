import Foundation

/// Serves bundled fixtures shaped exactly like real ERPNext responses, and
/// decodes them through the same pipeline as `LiveDataSource` — so demo mode
/// exercises the entire rendering stack with no server.
public struct DemoDataSource: DataSource {
    public init() {}

    public var displayName: String { "Demo Data" }

    public func ping() async throws {}

    public func companies() async throws -> [Company] {
        [Company(name: "Wind Power LLC", defaultCurrency: "USD")]
    }

    public func fiscalYears() async throws -> [FiscalYear] {
        [FiscalYear(name: "2025", startDate: "2025-01-01", endDate: "2025-12-31")]
    }

    public func runReport(_ reportName: String, filters: [String: FrappeValue]) async throws
        -> ReportResult {
        switch reportName {
        case StandardReports.profitAndLoss.name:
            return try ReportResult.decode(from: Data(DemoFixtures.profitAndLoss.utf8))
        case StandardReports.balanceSheet.name:
            return try ReportResult.decode(from: Data(DemoFixtures.balanceSheet.utf8))
        case StandardReports.cashFlow.name:
            return try ReportResult.decode(from: Data(DemoFixtures.cashFlow.utf8))
        case StandardReports.generalLedger.name:
            return try ReportResult.decode(from: Data(DemoFixtures.generalLedger.utf8))
        default:
            throw ERPNextError(
                message:
                    "\"\(reportName)\" isn't included in the demo data. Connect to an ERPNext server in Settings to run it.")
        }
    }

    public func metaBundle(for doctype: String) async throws -> MetaBundle {
        switch doctype {
        case "Account":
            return try MetaDecoder.bundle(from: Data(DemoFixtures.accountMeta.utf8))
        case "Sales Invoice":
            return try MetaDecoder.bundle(from: Data(DemoFixtures.salesInvoiceMeta.utf8))
        default:
            throw ERPNextError(
                message:
                    "\"\(doctype)\" isn't included in the demo data. Connect to an ERPNext server in Settings to browse it.")
        }
    }

    public func list(
        _ doctype: String, fields: [String], filters: [ListFilter],
        orderBy: String?, limitStart: Int, limitPageLength: Int
    ) async throws -> [Document] {
        let docs: [Document]
        switch doctype {
        case "Account":
            docs = try Document.list(from: Data(DemoFixtures.accountList.utf8))
        case "Sales Invoice":
            docs = try Document.list(from: Data(DemoFixtures.salesInvoiceList.utf8))
        case "Comment":
            docs = try Document.list(from: Data(DemoFixtures.commentDocs.utf8))
        case "Version":
            docs = try Document.list(from: Data(DemoFixtures.versionDocs.utf8))
        case "DocShare":
            docs = try Document.list(from: Data(DemoFixtures.shareDocs.utf8))
        case "File":
            docs = try Document.list(from: Data(DemoFixtures.fileDocs.utf8))
        default:
            return []
        }
        return Self.sort(Self.apply(filters, to: docs), by: orderBy)
    }

    public func openCounts(doctype: String, name: String) async throws -> [String: LinkCount]? {
        guard doctype == "Sales Invoice" else { return nil }
        return [
            "Payment Entry": LinkCount(total: 2, open: 1),
            "Journal Entry": LinkCount(total: 0, open: 0),
            "Sales Invoice": LinkCount(total: 0, open: 0),
        ]
    }

    public func count(_ doctype: String, filters: [ListFilter]) async throws -> Int? {
        let docs = try await list(
            doctype, fields: [], filters: filters, orderBy: nil, limitStart: 0,
            limitPageLength: Int.max)
        return docs.isEmpty ? nil : docs.count
    }

    /// Minimal `order_by` semantics ("field asc|desc") for demo parity.
    static func sort(_ docs: [Document], by orderBy: String?) -> [Document] {
        guard let orderBy else { return docs }
        let parts = orderBy.split(separator: " ")
        guard let field = parts.first.map(String.init) else { return docs }
        let descending = parts.count > 1 && parts[1].lowercased() == "desc"
        return docs.sorted { a, b in
            let left = a.raw[field]
            let right = b.raw[field]
            let ascending: Bool
            if let l = left?.doubleValue, let r = right?.doubleValue {
                ascending = l < r
            } else {
                ascending = (left?.stringValue ?? "") < (right?.stringValue ?? "")
            }
            return descending ? !ascending : ascending
        }
    }

    /// Minimal server-side filter semantics (`=` and `like`) so demo mode
    /// behaves like a live site for search and quick filters.
    static func apply(_ filters: [ListFilter], to docs: [Document]) -> [Document] {
        guard !filters.isEmpty else { return docs }
        return docs.filter { doc in
            filters.allSatisfy { filter in
                let actual = doc.raw[filter.fieldname]?.stringValue ?? ""
                switch filter.op {
                case "=":
                    return actual == (filter.value.stringValue ?? "")
                case "like":
                    let needle = (filter.value.stringValue ?? "")
                        .replacingOccurrences(of: "%", with: "").lowercased()
                    return needle.isEmpty || actual.lowercased().contains(needle)
                default:
                    return true
                }
            }
        }
    }

    public func reports() async throws -> [ReportInfo] {
        StandardReports.financialStatements.map {
            ReportInfo(
                name: $0.name, reportType: "Script Report", refDoctype: "GL Entry",
                module: "Accounts")
        }
    }

    public func fileData(path: String) async throws -> Data {
        guard path == "/files/PO-4451.txt" else {
            throw ERPNextError(message: "No demo file at \(path)")
        }
        return Data("Purchase order PO-4451 — demo attachment for ACC-SINV-2025-00042.".utf8)
    }

    public func workspaces() async throws -> [WorkspaceInfo] {
        [WorkspaceInfo(name: "Accounting", title: "Accounting", icon: "accounting")]
    }

    public func numberCardValue(cardName: String) async throws -> NumberCardValue? {
        switch cardName {
        case "Total Outstanding":
            return NumberCardValue(label: "Total Outstanding", value: .double(30380))
        case "Annual Income":
            return NumberCardValue(label: "Annual Income", value: .double(941470))
        default:
            return nil
        }
    }

    public func dashboardChart(name: String) async throws -> DashboardChartData? {
        guard name == "Income Trend" else { return nil }
        return DashboardChartData(
            name: name, label: "Income Trend", chartStyle: "Bar",
            labels: ["Q1", "Q2", "Q3", "Q4"],
            datasets: [
                DashboardChartData.Dataset(
                    name: "Income", values: [208150, 233010, 231520, 268790]),
                DashboardChartData.Dataset(
                    name: "Expenses", values: [161550, 175330, 171340, 200210]),
            ])
    }

    public func globalSearch(query: String) async throws -> [GlobalSearchHit] {
        guard !query.isEmpty else { return [] }
        var hits: [GlobalSearchHit] = []
        let invoices = try Document.list(from: Data(DemoFixtures.salesInvoiceList.utf8))
        for doc in invoices
        where doc.name.localizedCaseInsensitiveContains(query)
            || (doc["customer_name"]?.stringValue ?? "").localizedCaseInsensitiveContains(query) {
            hits.append(
                GlobalSearchHit(
                    doctype: "Sales Invoice", name: doc.name,
                    content: doc["customer_name"]?.nonEmptyString))
        }
        let accounts = try Document.list(from: Data(DemoFixtures.accountList.utf8))
        for doc in accounts where doc.name.localizedCaseInsensitiveContains(query) {
            hits.append(GlobalSearchHit(doctype: "Account", name: doc.name))
        }
        return hits
    }

    public func searchLink(doctype: String, query: String) async throws -> [LinkOption] {
        let needle = query.lowercased()
        switch doctype {
        case "Customer":
            let customers = ["Grant Plastics Ltd.", "Northwind Research", "Zany Brainy"]
            return customers
                .filter { needle.isEmpty || $0.lowercased().contains(needle) }
                .map { LinkOption(value: $0) }
        case "Item":
            // Code plus name, as the server's search returns them — the
            // invoice's line items type-ahead against these.
            return Self.items
                .filter {
                    needle.isEmpty || $0.code.lowercased().contains(needle)
                        || $0.name.lowercased().contains(needle)
                }
                .map { LinkOption(value: $0.code, description: $0.name) }
        default:
            return []
        }
    }

    private struct DemoItem {
        let code: String
        let name: String
        let uom: String
        let price: Double
    }

    private static let items = [
        DemoItem(code: "WT-1000", name: "Wind Turbine 1kW", uom: "Nos", price: 1850),
        DemoItem(code: "WT-2400", name: "Wind Turbine 2.4kW", uom: "Nos", price: 2400),
        DemoItem(code: "MNT-KIT", name: "Mounting Kit", uom: "Set", price: 95),
        DemoItem(code: "INV-5000", name: "Grid-Tie Inverter 5kW", uom: "Nos", price: 1290),
        DemoItem(code: "CBL-10", name: "Cable Harness 10m", uom: "Nos", price: 48),
    ]

    /// Shaped like the server's answer, working values included: the rate
    /// comes back as zero beside the list price it is to be derived from,
    /// and the item is found whatever case it was typed in.
    public func itemDetails(context: [String: FrappeValue]) async throws
        -> [String: FrappeValue]? {
        let code = context[ItemDetails.itemField]?.nonEmptyString ?? ""
        guard let item = Self.items.first(where: { $0.code.lowercased() == code.lowercased() })
        else {
            throw ERPNextError(message: "Item \(code) not found", statusCode: 404)
        }
        let quantity = context["qty"]?.doubleValue.flatMap { $0 == 0 ? nil : $0 } ?? 1
        return [
            "item_code": .string(item.code),
            "item_name": .string(item.name),
            "description": .string(item.name),
            "uom": .string(item.uom),
            "stock_uom": .string(item.uom),
            "conversion_factor": .double(1),
            "qty": .double(quantity),
            "stock_qty": .double(quantity),
            "price_list_rate": .double(item.price),
            "base_price_list_rate": .double(item.price),
            "discount_percentage": .double(0),
            "discount_amount": .double(0),
            "rate": .double(0),
            "amount": .double(0),
            "has_serial_no": .int(0),
            "has_batch_no": .int(0),
        ]
    }

    public func document(_ doctype: String, name: String) async throws -> Document {
        let fixtures: [String: String] = [
            "Sales Invoice": DemoFixtures.salesInvoiceDocs,
            "Account": DemoFixtures.accountDocs,
            "Workspace": DemoFixtures.workspaceDocs,
        ]
        guard let fixture = fixtures[doctype] else {
            throw ERPNextError(
                message:
                    "\"\(doctype)\" documents aren't included in the demo data. Connect to an ERPNext server in Settings.")
        }
        let docs = try Document.list(from: Data(fixture.utf8))
        if let match = docs.first(where: { $0.name == name }) {
            return match
        }
        // Any document not individually fixtured gets a representative one, so
        // link navigation stays alive in demo mode.
        guard let first = docs.first else {
            throw ERPNextError(message: "No demo document for \(doctype)")
        }
        return first
    }
}
