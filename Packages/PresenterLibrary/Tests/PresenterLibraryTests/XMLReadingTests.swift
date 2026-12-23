import Foundation
import os
import Testing
@testable import PresenterLibrary

/// The delegate's second guard: the check on the bytes lets no declaration reach the parser, so the callbacks are
/// called here directly.
struct XMLReadingTests {
    /// Calls one callback, then reads a part that is fine by itself.
    private func expectRefused(after report: (XMLReading, XMLParser) -> Void) {
        let visits = OSAllocatedUnfairLock(initialState: 0)
        let reading = XMLReading(tick: {}, visit: { _, _ in visits.withLock { $0 += 1 } })

        report(reading, XMLParser(data: Data()))

        #expect(throws: XMLScanError.documentType) { try reading.parse(Data("<a/>".utf8)) }
        #expect(visits.withLock { $0 } == 0)
    }

    @Test func anInternalEntityDeclarationRefusesThePart() {
        expectRefused { $0.parser($1, foundInternalEntityDeclarationWithName: "e", value: "text") }
    }

    @Test func anExternalEntityDeclarationRefusesThePart() {
        expectRefused {
            $0.parser($1, foundExternalEntityDeclarationWithName: "e", publicID: nil, systemID: "file:///nowhere")
        }
    }

    @Test func anUnparsedEntityDeclarationRefusesThePart() {
        expectRefused {
            $0.parser($1, foundUnparsedEntityDeclarationWithName: "e", publicID: nil, systemID: "file:///nowhere",
                      notationName: "n")
        }
    }
}
