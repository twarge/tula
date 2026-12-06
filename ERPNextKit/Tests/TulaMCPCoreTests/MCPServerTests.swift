import ERPNextKit
import Foundation
import Testing

@testable import TulaMCPCore

/// The server end to end — a JSON-RPC line in, a line out — over the demo
/// data, which is shaped exactly like a live site's responses.
struct MCPServerTests {
    private let server = MCPServer(source: DemoDataSource())

    private func send(_ line: String) async throws -> [String: JSON] {
        let handled = await server.handle(line: line)
        let reply = try #require(handled)
        #expect(!reply.contains("\n"), "a reply must be a single line")
        return try #require(JSON.decode(from: Data(reply.utf8)).objectValue)
    }

    /// Calls a tool and returns its decoded result and whether it failed.
    private func call(_ tool: String, _ arguments: String = "{}") async throws
        -> (result: JSON, text: String, isError: Bool) {
        let reply = try await send(
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#)
        let result = try #require(reply["result"]?.objectValue)
        let text = try #require(
            result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
        let isError = result["isError"]?.boolValue ?? false
        return ((try? JSON.decode(from: Data(text.utf8))) ?? .null, text, isError)
    }

    // MARK: Protocol

    @Test func initializeAgreesOnAVersionTheClientAskedFor() async throws {
        let reply = try await send(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        #expect(reply["id"] == 1)
        let result = try #require(reply["result"]?.objectValue)
        #expect(result["protocolVersion"] == "2025-03-26")
        #expect(result["serverInfo"]?.objectValue?["name"] == "tula")
        #expect(result["capabilities"]?.objectValue?["tools"] != nil)
        #expect(result["instructions"]?.stringValue?.contains("Demo Data") == true)
    }

    @Test func initializeOffersItsNewestVersionForOneItDoesNotKnow() async throws {
        let reply = try await send(
            #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        #expect(reply["id"] == "a")
        #expect(
            reply["result"]?.objectValue?["protocolVersion"]?.stringValue ==
            MCPServer.protocolVersions[0])
    }

    @Test func notificationsGetNoReply() async {
        let reply = await server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(reply == nil)
    }

    @Test func unknownMethodAndBadJSONAreJSONRPCErrors() async throws {
        let unknown = try await send(#"{"jsonrpc":"2.0","id":2,"method":"nope"}"#)
        #expect(unknown["error"]?.objectValue?["code"] == -32601)
        let garbage = try await send("{not json")
        #expect(garbage["error"]?.objectValue?["code"] == -32700)
        let ping = try await send(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#)
        #expect(ping["result"] == [:])
    }

    @Test func everyToolIsListedReadOnlyWithAnObjectSchema() async throws {
        let reply = try await send(#"{"jsonrpc":"2.0","id":4,"method":"tools/list"}"#)
        let tools = try #require(reply["result"]?.objectValue?["tools"]?.arrayValue)
        #expect(tools.count == Tool.all.count)
        #expect(Set(Tool.all.map(\.name)).count == Tool.all.count, "tool names are unique")
        for tool in tools {
            let object = try #require(tool.objectValue)
            #expect(object["inputSchema"]?.objectValue?["type"] == "object")
            #expect(object["annotations"]?.objectValue?["readOnlyHint"] == true)
            let properties = object["inputSchema"]?.objectValue?["properties"]?.objectValue ?? [:]
            for name in object["inputSchema"]?.objectValue?["required"]?.arrayValue ?? [] {
                #expect(properties[name.stringValue ?? ""] != nil, "required argument is declared")
            }
        }
    }

    @Test func unknownToolIsAProtocolError() async throws {
        let reply = try await send(
            #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"delete_everything"}}"#)
        #expect(reply["error"]?.objectValue?["code"] == -32602)
    }

    // MARK: Tools

    @Test func siteInfo() async throws {
        let (result, _, isError) = try await call("get_site_info")
        #expect(!isError)
        #expect(result.objectValue?["site"] == "Demo Data")
        #expect(
            result.objectValue?["companies"]?.arrayValue?.first?.objectValue?["name"] ==
            "Wind Power LLC")
        #expect(
            result.objectValue?["fiscal_years"]?.arrayValue?.first?.objectValue?["end"] ==
            "2025-12-31")
    }

    @Test func schemaListsDataFieldsAndSkipsLayout() async throws {
        let (result, _, isError) = try await call("get_doctype_schema", #"{"doctype":"Sales Invoice"}"#)
        #expect(!isError)
        let fields = try #require(result.objectValue?["fields"]?.arrayValue)
        #expect(!fields.isEmpty)
        let types = Set(fields.compactMap { $0.objectValue?["fieldtype"]?.stringValue })
        #expect(types.isDisjoint(with: ["Section Break", "Column Break", "Tab Break"]))
        #expect(fields.allSatisfy { $0.objectValue?["fieldname"]?.nonEmptyString != nil })
    }

    @Test func listDocumentsFiltersAndPages() async throws {
        let (all, _, _) = try await call("list_documents", #"{"doctype":"Sales Invoice","limit":500}"#)
        let documents = try #require(all.objectValue?["documents"]?.arrayValue)
        #expect(documents.count > 1)
        #expect(all.objectValue?["has_more"] == false)

        // The demo source ignores the page length; a server that returns
        // more than was asked for must not overrun the limit either.
        let (page, _, _) = try await call(
            "list_documents", #"{"doctype":"Sales Invoice","limit":1,"order_by":"name asc"}"#)
        #expect(page.objectValue?["returned"] == 1)
        #expect(page.objectValue?["has_more"] == true)

        let first = try #require(documents.first?.objectValue?["name"]?.stringValue)
        let (one, _, _) = try await call(
            "list_documents",
            #"{"doctype":"Sales Invoice","filters":[["name","=","\#(first)"]]}"#)
        #expect(one.objectValue?["returned"] == 1)
        let (count, _, _) = try await call(
            "count_documents", #"{"doctype":"Sales Invoice","filters":{"name":"\#(first)"}}"#)
        #expect(count.objectValue?["count"] == 1)
    }

    @Test func getDocumentDropsEmptyValuesAndChildRowBoilerplate() async throws {
        // The one invoice the demo data fixtures in full.
        let name = "ACC-SINV-2025-00042"
        let (document, text, isError) = try await call(
            "get_document", #"{"doctype":"Sales Invoice","name":"\#(name)"}"#)
        #expect(!isError, "\(text)")
        #expect(document.objectValue?["name"]?.stringValue == name)
        #expect(!text.contains(":null"))
        #expect(!text.contains("\"parenttype\""))
    }

    @Test func runReportReturnsRowsInColumnOrderWithDepth() async throws {
        let (result, text, isError) = try await call(
            "run_report", #"{"report":"Profit and Loss Statement","filters":{"company":"Wind Power LLC"},"limit":5}"#)
        #expect(!isError, "\(text)")
        let columns = try #require(result.objectValue?["columns"]?.arrayValue)
        let rows = try #require(result.objectValue?["rows"]?.arrayValue)
        #expect(rows.count == 5)
        #expect(result.objectValue?["has_more"] == true)
        #expect(columns.last?.objectValue?["fieldname"] == "indent")
        #expect(
            columns.filter { $0.objectValue?["fieldname"] == "indent" }.count == 1)
        for row in rows {
            #expect(row.arrayValue?.count == columns.count)
        }
        let total = try #require(result.objectValue?["total_rows"]?.intValue)
        let (rest, _, _) = try await call(
            "run_report", #"{"report":"Profit and Loss Statement","offset":5,"limit":2000}"#)
        #expect(rest.objectValue?["returned"]?.intValue == total - 5)
        #expect(rest.objectValue?["has_more"] == false)
    }

    @Test func standardStatementsComeWithFiltersThatRun() async throws {
        let (result, _, _) = try await call("get_report_filters", #"{"report":"Balance Sheet"}"#)
        let example = try #require(result.objectValue?["example_filters"]?.objectValue)
        #expect(example["company"] == "Wind Power LLC")
        #expect(example["from_fiscal_year"] == "2025")
        #expect(example["accumulated_values"] == 1)
    }

    @Test func searchAndFind() async throws {
        let (search, _, _) = try await call("search", #"{"query":"SINV"}"#)
        #expect(!(search.objectValue?["results"]?.arrayValue?.isEmpty ?? true))
        let (found, _, _) = try await call("find_documents", #"{"doctype":"Customer","query":"north"}"#)
        #expect(
            found.objectValue?["matches"]?.arrayValue?.first?.objectValue?["name"] ==
            "Northwind Research")
    }

    @Test func aToolFailureIsAResultTheModelCanRead() async throws {
        let (_, missing, missingIsError) = try await call("get_document", #"{"doctype":"Sales Invoice"}"#)
        #expect(missingIsError)
        #expect(missing.contains("\"name\""))

        let (_, server, serverIsError) = try await call("run_report", #"{"report":"No Such Report"}"#)
        #expect(serverIsError)
        #expect(server.contains("No Such Report"))

        let (_, filter, filterIsError) = try await call(
            "list_documents", #"{"doctype":"Account","filters":[["name","~","x"]]}"#)
        #expect(filterIsError)
        #expect(filter.contains("operator"))
    }

    // MARK: Arguments

    @Test func filtersAcceptTheWireFormAndTheShorthands() throws {
        func parse(_ json: String) throws -> [ListFilter] {
            try Arguments(values: ["filters": JSON.decode(from: Data(json.utf8))]).filters()
        }
        let expected = [ListFilter("status", "=", "Paid")]
        #expect(try parse(#"[["status","=","Paid"]]"#) == expected)
        #expect(try parse(#"[["Sales Invoice","status","=","Paid"]]"#) == expected)
        #expect(try parse(#"["status","=","Paid"]"#) == expected)
        #expect(try parse(#"{"status":"Paid"}"#) == expected)
        #expect(try parse(#""[[\"status\",\"=\",\"Paid\"]]""#) == expected)
        #expect(
            try parse(#"{"grand_total":[">",100],"status":["in",["Paid","Unpaid"]]}"#) ==
            [
                ListFilter("grand_total", ">", 100),
                ListFilter("status", "in", ["Paid", "Unpaid"]),
            ])
        // A two-element list that isn't [operator, value] is a plain value.
        #expect(
            try parse(#"{"cost_center":["Main","West"]}"#) ==
            [ListFilter("cost_center", "=", ["Main", "West"])])
        #expect(throws: (any Error).self) { try parse(#"[["status","Paid"]]"#) }
        #expect(throws: (any Error).self) { try parse(#""not json""#) }
    }
}
