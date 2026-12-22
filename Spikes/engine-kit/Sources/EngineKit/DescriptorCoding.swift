import Foundation

private let paramErr = -50
private let formAbsolutePosition = "indx", formProperty = "prop"
private let maxDecodeDepth = 32

func fourCharCode(_ code: String) throws(AEFailure) -> FourCharCode {
    if code.count == 10, code.hasPrefix("0x"), let number = UInt32(code.dropFirst(2), radix: 16) { return number }
    guard let bytes = code.data(using: .macOSRoman), bytes.count == 4 else {
        throw AEFailure(code: paramErr, message: "not a four-character code: \(code)")
    }
    return bytes.reduce(0) { $0 << 8 | FourCharCode($1) }
}

/// The spelling the sdef uses: letters when all four are printable ASCII, otherwise `0x` and 8 digits.
func codeString(_ code: FourCharCode) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
    guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else {
        let digits = String(code, radix: 16)
        return "0x" + String(repeating: "0", count: 8 - digits.count) + digits
    }
    return String(decoding: bytes, as: UTF8.self)
}

extension AppleEvent {
    func descriptor(target: NSAppleEventDescriptor) throws(AEFailure) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: try fourCharCode(eventClass), eventID: try fourCharCode(eventID),
            targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        if let direct {
            event.setParam(try direct.descriptor(), forKeyword: AEKeyword(keyDirectObject))
        }
        for (key, value) in params {
            event.setParam(try value.descriptor(), forKeyword: try fourCharCode(key))
        }
        return event
    }
}

extension AEValue {
    func descriptor() throws(AEFailure) -> NSAppleEventDescriptor {
        switch self {
        case .none: return .null()
        case .int(let value):
            if let small = Int32(exactly: value) { return NSAppleEventDescriptor(int32: small) }
            return try make(DescType(typeSInt64), withUnsafeBytes(of: Int64(value)) { Data($0) })
        case .real(let value): return NSAppleEventDescriptor(double: value)
        case .bool(let value): return NSAppleEventDescriptor(boolean: value)
        case .text(let value): return NSAppleEventDescriptor(string: value)
        case .enumCode(let code): return NSAppleEventDescriptor(enumCode: try fourCharCode(code))
        case .type(let code): return NSAppleEventDescriptor(typeCode: try fourCharCode(code))
        case .file(let url): return NSAppleEventDescriptor(fileURL: url)
        case .object(let specifier): return try specifier.descriptor()
        case .list(let values):
            let list = NSAppleEventDescriptor.list()
            for value in values { list.insert(try value.descriptor(), at: 0) }  // 0 appends
            return list
        case .record(let fields):
            let record = NSAppleEventDescriptor.record()
            for (key, value) in fields {
                record.setDescriptor(try value.descriptor(), forKeyword: try fourCharCode(key))
            }
            return record
        case .unsupported(let type):
            throw AEFailure(code: paramErr, message: "cannot send a value of type \(type)")
        }
    }

    /// Decodes a reply value. Never fails: an unknown type must not turn a command that worked into an error.
    init(_ descriptor: NSAppleEventDescriptor, depth: Int = 0) {
        let type = descriptor.descriptorType
        let unsupported = AEValue.unsupported(codeString(type))
        guard depth < maxDecodeDepth else { self = unsupported; return }
        switch codeString(type) {
        case "null": self = .none
        case "true", "fals", "bool": self = .bool(descriptor.booleanValue)
        case "shor", "long", "comp", "ushr", "magn":
            let wide = descriptor.coerce(toDescriptorType: DescType(typeSInt64))
            self = wide?.data.littleEndianInt64.map { .int(Int($0)) } ?? unsupported
        case "sing", "doub", "ldbl": self = .real(descriptor.doubleValue)
        case "enum": self = .enumCode(codeString(descriptor.enumCodeValue))
        case "type": self = .type(codeString(descriptor.typeCodeValue))
        case "furl", "alis", "bmrk": self = descriptor.fileURLValue.map { .file($0) } ?? unsupported
        case "obj ": self = ObjectSpecifier(descriptor, depth: depth).map { .object($0) } ?? unsupported
        case "list":
            self = .list(descriptor.items.map { AEValue($0, depth: depth + 1) })
        case "reco":
            var fields: [String: AEValue] = [:]
            for index in 0..<descriptor.numberOfItems {
                let key = descriptor.keywordForDescriptor(at: index + 1)
                if let value = descriptor.atIndex(index + 1) {
                    fields[codeString(key)] = AEValue(value, depth: depth + 1)
                }
            }
            self = .record(fields)
        default: self = descriptor.stringValue.map { .text($0) } ?? unsupported
        }
    }
}

extension ObjectSpecifier {
    func descriptor() throws(AEFailure) -> NSAppleEventDescriptor {
        switch self {
        case .application: return .null()
        case .index(let cls, let index, let container):
            return try Self.make(
                want: cls, form: formAbsolutePosition, data: AEValue.int(index).descriptor(), from: container)
        case .property(let code, let container):
            return try Self.make(
                want: "prop", form: formProperty, data: AEValue.type(code).descriptor(), from: container)
        case .every(let cls, let container):
            let all = withUnsafeBytes(of: FourCharCode(kAEAll)) { Data($0) }
            return try Self.make(
                want: cls, form: formAbsolutePosition,
                data: EngineKit.make(DescType(typeAbsoluteOrdinal), all), from: container)
        }
    }

    private static func make(
        want: String, form: String, data: NSAppleEventDescriptor, from container: ObjectSpecifier
    ) throws(AEFailure) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(try AEValue.type(want).descriptor(), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(try AEValue.enumCode(form).descriptor(), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(data, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(try container.descriptor(), forKeyword: AEKeyword(keyAEContainer))
        guard let specifier = record.coerce(toDescriptorType: DescType(typeObjectSpecifier)) else {
            throw AEFailure(code: paramErr, message: "could not build an object specifier")
        }
        return specifier
    }

    /// Nil for forms EngineKit does not model (unique id, name, ranges, tests).
    init?(_ descriptor: NSAppleEventDescriptor, depth: Int) {
        guard depth < maxDecodeDepth else { return nil }
        if descriptor.descriptorType == DescType(typeNull) { self = .application; return }
        guard descriptor.descriptorType == DescType(typeObjectSpecifier),
              let want = descriptor.forKeyword(AEKeyword(keyAEDesiredClass)),
              let form = descriptor.forKeyword(AEKeyword(keyAEKeyForm)),
              let data = descriptor.forKeyword(AEKeyword(keyAEKeyData)),
              let from = descriptor.forKeyword(AEKeyword(keyAEContainer)),
              let container = ObjectSpecifier(from, depth: depth + 1)
        else { return nil }
        let cls = codeString(want.typeCodeValue)
        switch (codeString(form.enumCodeValue), AEValue(data, depth: depth + 1)) {
        case (formProperty, .type(let code)): self = .property(code, of: container)
        case (formAbsolutePosition, .int(let index)): self = .index(cls: cls, index, of: container)
        case (formAbsolutePosition, .unsupported("abso")):
            guard data.data == withUnsafeBytes(of: FourCharCode(kAEAll), { Data($0) }) else { return nil }
            self = .every(cls: cls, of: container)
        default: return nil
        }
    }
}

private func make(_ type: DescType, _ data: Data) throws(AEFailure) -> NSAppleEventDescriptor {
    guard let descriptor = NSAppleEventDescriptor(descriptorType: type, data: data) else {
        throw AEFailure(code: paramErr, message: "could not build a \(codeString(type)) value")
    }
    return descriptor
}

private extension NSAppleEventDescriptor {
    /// Items of a list, in order.
    var items: [NSAppleEventDescriptor] {
        (0..<numberOfItems).compactMap { atIndex($0 + 1) }
    }
}

private extension Data {
    var littleEndianInt64: Int64? {
        guard count == 8 else { return nil }
        return reversed().reduce(0) { $0 << 8 | Int64($1) }
    }
}
