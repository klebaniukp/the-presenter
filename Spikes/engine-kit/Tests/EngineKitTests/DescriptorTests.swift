import Foundation
import Testing
@testable import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name

private func code(_ text: String) throws -> FourCharCode { try fourCharCode(text) }

/// Checks one level of an object specifier against raw codes, without using our decoder.
private func check(
    _ descriptor: NSAppleEventDescriptor?, want: String, form: String,
    data: (NSAppleEventDescriptor) -> Bool
) throws -> NSAppleEventDescriptor? {
    let descriptor = try #require(descriptor)
    #expect(try descriptor.descriptorType == code("obj "))
    #expect(try descriptor.forKeyword(code("want"))?.typeCodeValue == code(want))
    #expect(try descriptor.forKeyword(code("form"))?.enumCodeValue == code(form))
    #expect(data(try #require(descriptor.forKeyword(code("seld")))))
    return try descriptor.forKeyword(code("from"))
}

private let slide3 = ObjectSpecifier.index(cls: "KnSd", 3, of: .index(cls: "docu", 1, of: .application))

@Test func slideThreeOfDocumentOneIsNested() throws {
    let document = try check(slide3.descriptor(), want: "KnSd", form: "indx") { $0.int32Value == 3 }
    let application = try check(document, want: "docu", form: "indx") { $0.int32Value == 1 }
    #expect(try application?.descriptorType == code("null"))
}

@Test func propertyReadIsGetDataWithPropertySpecifier() throws {
    let event = AppleEvent.get(.property("pnam", of: slide3), name: "name")
    let descriptor = try event.descriptor(target: .null())
    #expect(try descriptor.eventClass == code("core"))
    #expect(try descriptor.eventID == code("getd"))
    let property = descriptor.paramDescriptor(forKeyword: try code("----"))
    let slide = try check(property, want: "prop", form: "prop") { (try? $0.typeCodeValue == code("pnam")) == true }
    _ = try check(slide, want: "KnSd", form: "indx") { $0.int32Value == 3 }
}

@Test func everyElementUsesTheAllOrdinal() throws {
    let all = ObjectSpecifier.every(cls: "KnSd", of: .application)
    _ = try check(all.descriptor(), want: "KnSd", form: "indx") { data in
        guard let abso = try? code("abso"), let ordinal = try? code("all ") else { return false }
        return data.descriptorType == abso && data.data == withUnsafeBytes(of: ordinal) { Data($0) }
    }
}

@Test func recordParameterKeepsItsKeys() throws {
    let options = AEValue.record(["Kxps": .bool(true), "Kxpf": .enumCode("Kpng"), "Kxpn": .real(0.5)])
    let event = AppleEvent(name: "export", eventClass: "Knst", eventID: "expo", params: ["exop": options])
    let record = try #require(try event.descriptor(target: .null()).paramDescriptor(forKeyword: try code("exop")))
    #expect(try record.descriptorType == code("reco"))
    #expect(record.numberOfItems == 3)
    #expect(try record.forKeyword(code("Kxps"))?.booleanValue == true)
    #expect(try record.forKeyword(code("Kxpf"))?.enumCodeValue == code("Kpng"))
    #expect(try record.forKeyword(code("Kxpn"))?.doubleValue == 0.5)
}

@Test(arguments: [("0x00cc0018", 0x00CC_0018), ("Kpng", 0x4B70_6E67)] as [(String, UInt32)])
func enumerationCodeSpellings(text: String, number: UInt32) throws {
    let descriptor = try AEValue.enumCode(text).descriptor()
    #expect(try descriptor.descriptorType == code("enum"))
    #expect(descriptor.enumCodeValue == number)
    #expect(AEValue(descriptor) == .enumCode(text))
}

@Test(arguments: ["", "abc", "abcde", "0x00cc001", "0x00cc00zz", "żółw"])
func badCodeFailsInsteadOfSendingSomethingElse(text: String) {
    #expect(throws: AEFailure.self) { try fourCharCode(text) }
}

@Test(arguments: [
    AEValue.none, .int(7), .int(-1), .int(5_000_000_000), .real(1.25), .bool(true), .bool(false),
    .text("zażółć"), .type("msng"), .file(URL(filePath: "/tmp/deck.key")),
    .object(slide3), .object(.property("pnam", of: slide3)), .object(.every(cls: "KnSd", of: .application)),
    .list([.int(3), .text("a"), .list([])]), .record(["pnam": .text("x"), "ID  ": .int(1)]),
])
func valuesSurviveARoundTrip(value: AEValue) throws {
    #expect(AEValue(try value.descriptor()) == value)
}

@Test func unmodelledSpecifierIsReportedNotFailed() throws {
    let byID = try #require(try slide3.descriptor().coerce(toDescriptorType: code("reco")))
    byID.setDescriptor(NSAppleEventDescriptor(enumCode: try code("ID  ")), forKeyword: try code("form"))
    let specifier = try #require(byID.coerce(toDescriptorType: try code("obj ")))
    #expect(AEValue(specifier) == .unsupported("obj "))
    #expect(throws: AEFailure.self) { try AEValue.unsupported("obj ").descriptor() }
}
