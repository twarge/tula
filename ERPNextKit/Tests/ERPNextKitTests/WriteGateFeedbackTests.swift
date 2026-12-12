import Foundation
import Testing

@testable import ERPNextKit

/// A tap as the user opens the lock and another as they close it, and one
/// for each write they asked for as it completes or fails: each once, and
/// none for what the app does on its own.
struct WriteGateFeedbackTests {
    @Test func openingAndClosingTheLockByHandCountOnceEach() {
        var feedback = WriteGateFeedback()
        feedback.lockChanged(from: false, to: true, byUser: true)
        #expect(feedback.unlocks == 1)
        #expect(feedback.locks == 0)
        feedback.lockChanged(from: true, to: false, byUser: true)
        #expect(feedback.unlocks == 1)
        #expect(feedback.locks == 1)
    }

    @Test func theLockClosingItselfIsNotCounted() {
        var feedback = WriteGateFeedback()
        // The connection settings changed with the lock closed, as it starts.
        feedback.lockChanged(from: false, to: false, byUser: false)
        #expect(feedback == WriteGateFeedback())

        feedback.lockChanged(from: false, to: true, byUser: true)
        // The connection settings changed under the open lock.
        feedback.lockChanged(from: true, to: false, byUser: false)
        #expect(feedback.locks == 0)
        // Opening it again is the user's doing, as before.
        feedback.lockChanged(from: false, to: true, byUser: true)
        #expect(feedback.unlocks == 2)
    }

    @Test func aTapThatLeavesTheLockAsItWasIsNotCounted() {
        var feedback = WriteGateFeedback()
        // Two taps while the lock is still opening: the second finds it open.
        feedback.lockChanged(from: false, to: true, byUser: true)
        feedback.lockChanged(from: true, to: true, byUser: true)
        #expect(feedback.unlocks == 1)

        feedback.lockChanged(from: true, to: false, byUser: true)
        feedback.lockChanged(from: false, to: false, byUser: true)
        #expect(feedback.locks == 1)
    }

    @Test func aWriteCountsOnceAsItCompletesOrFails() {
        var feedback = WriteGateFeedback()
        feedback.writeEnded(.saveDocument, error: nil)
        feedback.writeEnded(.submitDocument, error: nil)
        #expect(feedback.completions == 2)
        #expect(feedback.failures == 0)

        feedback.writeEnded(
            .saveDocument,
            error: ERPNextError(
                message: "Document has been modified after you have opened it",
                statusCode: 409, excType: "TimestampMismatchError"))
        feedback.writeEnded(.deleteDocument, error: URLError(.notConnectedToInternet))
        #expect(feedback.completions == 2)
        #expect(feedback.failures == 2)
        // Writes move no lock.
        #expect(feedback.unlocks == 0)
        #expect(feedback.locks == 0)
    }

    @Test func everyWriteCountsButTheSortSavedBehindAList() {
        for method in WriteMethod.allCases {
            var feedback = WriteGateFeedback()
            feedback.writeEnded(method, error: nil)
            feedback.writeEnded(method, error: ERPNextError(message: "Refused"))
            // A change of sort is saved to Desk without a word either way.
            let counted = method == .saveUserSettings ? 0 : 1
            #expect(feedback.completions == counted, "\(method)")
            #expect(feedback.failures == counted, "\(method)")
        }
    }

    // MARK: - From the client

    /// Counts on the main actor what a client says of its writes, as the
    /// app's model does.
    @MainActor private final class Gate {
        var feedback = WriteGateFeedback()

        func session(host: String) throws -> WriteSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubWriteServer.self]
            let client = WriteClient(
                configuration: ServerConfiguration(
                    baseURL: try #require(URL(string: "https://\(host)")),
                    apiKey: "key", apiSecret: "secret"),
                session: URLSession(configuration: configuration)
            ) { @MainActor [weak self] method, error in
                self?.feedback.writeEnded(method, error: error)
            }
            return WriteSession(client: client, user: "ada@example.com")
        }
    }

    @MainActor @Test func theClientSaysHowEachWriteEnded() async throws {
        let gate = Gate()
        let invoice = (doctype: "Sales Invoice", name: "ACC-SINV-2025-00042")
        let file = Data("XYZ".utf8)

        // A form post and an upload, the two shapes a write takes.
        let taking = try gate.session(host: "erp.example.com")
        try await taking.cancel(doctype: invoice.doctype, name: invoice.name)
        #expect(gate.feedback.completions == 1)
        try await taking.uploadAttachment(
            fileName: "a.pdf", data: file, doctype: invoice.doctype, name: invoice.name)
        #expect(gate.feedback.completions == 2)
        #expect(gate.feedback.failures == 0)

        // The server refuses: the caller gets the error, and it is counted.
        let refusing = try gate.session(host: StubWriteServer.refusingHost)
        await #expect(throws: ERPNextError.self) {
            try await refusing.cancel(doctype: invoice.doctype, name: invoice.name)
        }
        #expect(gate.feedback.failures == 1)
        await #expect(throws: ERPNextError.self) {
            try await refusing.uploadAttachment(
                fileName: "a.pdf", data: file, doctype: invoice.doctype, name: invoice.name)
        }
        #expect(gate.feedback.failures == 2)

        // No answer at all fails the same way.
        let unreachable = try gate.session(host: StubWriteServer.unreachableHost)
        await #expect(throws: URLError.self) {
            try await unreachable.cancel(doctype: invoice.doctype, name: invoice.name)
        }
        #expect(gate.feedback.failures == 3)
        #expect(gate.feedback.completions == 2)

        // The sort goes through the same client and is felt neither way.
        try await taking.saveUserListSort(
            doctype: invoice.doctype, existingSettings: nil, sortBy: "name", descending: true)
        await #expect(throws: ERPNextError.self) {
            try await refusing.saveUserListSort(
                doctype: invoice.doctype, existingSettings: nil, sortBy: "name",
                descending: true)
        }
        #expect(gate.feedback.completions == 2)
        #expect(gate.feedback.failures == 3)
    }
}

/// Takes every write of a URLSession it is installed in, but for two hosts:
/// one answers as a server that refuses the write, the other never answers.
/// It keeps nothing, so tests can share it.
private final class StubWriteServer: URLProtocol {
    static let refusingHost = "refusing.example.com"
    static let unreachableHost = "unreachable.example.com"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host() != Self.unreachableHost else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let refuses = url.host() == Self.refusingHost
        if let response = HTTPURLResponse(
            url: url, statusCode: refuses ? 417 : 200, httpVersion: nil, headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(
            self,
            didLoad: Data(
                (refuses ? #"{"exc_type": "ValidationError"}"# : #"{"message": "ok"}"#).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
