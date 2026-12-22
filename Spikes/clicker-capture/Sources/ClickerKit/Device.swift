/// A HID usage: a page and an id on it.
public struct Usage: Hashable, Codable, Sendable {
    public let page, id: UInt32

    public init(page: UInt32, id: UInt32) {
        self.page = page
        self.id = id
    }
}

extension Usage {
    static let genericDesktopPage: UInt32 = 0x01
    public static let keyboardPage: UInt32 = 0x07
    static let buttonPage: UInt32 = 0x09
    public static let consumerPage: UInt32 = 0x0C
    static let touchPad = Usage(page: 0x0D, id: 0x05)
}

/// One HID interface as the I/O Registry describes it.
public struct Interface: Equatable, Sendable {
    public let registryID: UInt64
    public let vendor, product, location: Int?
    public let transport: String?
    public let builtIn: Bool
    /// Another process has an exclusive open on it.
    public let heldByOther: Bool
    public let primary: Usage?
    public let usages: [Usage]
    public let elements: [Usage]
    /// Shown to the owner, never used in a decision.
    public let name: String?

    public init(
        registryID: UInt64, vendor: Int?, product: Int?, location: Int?, transport: String?, builtIn: Bool,
        heldByOther: Bool, primary: Usage?, usages: [Usage], elements: [Usage], name: String? = nil
    ) {
        self.registryID = registryID
        self.vendor = vendor
        self.product = product
        self.location = location
        self.transport = transport
        self.builtIn = builtIn
        self.heldByOther = heldByOther
        self.primary = primary
        self.usages = usages
        self.elements = elements
        self.name = name
    }

    /// Its primary usage is Mouse or Pointer. Such an interface is never captured.
    var isPointer: Bool { isPointerUsage(primary) }
}

private func isPointerUsage(_ usage: Usage?) -> Bool {
    usage?.page == Usage.genericDesktopPage && (usage?.id == 0x01 || usage?.id == 0x02)
}

/// How an interface describes itself. It survives a replug: no registry id, no location.
public struct InterfaceShape: Hashable, Codable, Sendable {
    public let primary: Usage?
    public let usages, elements: Set<Usage>

    public init(of interface: Interface) {
        primary = interface.primary
        usages = Set(interface.usages)
        elements = Set(interface.elements)
    }

    var isPointer: Bool { isPointerUsage(primary) }
}

/// One physical thing: the interfaces with the same vendor, product, transport and location.
public struct GroupKey: Hashable, Codable, Sendable {
    public let vendor, product, location: Int?
    public let transport: String?

    public init(vendor: Int?, product: Int?, location: Int?, transport: String?) {
        self.vendor = vendor
        self.product = product
        self.location = location
        self.transport = transport
    }

    public init(of interface: Interface) {
        self.init(
            vendor: interface.vendor, product: interface.product, location: interface.location,
            transport: interface.transport)
    }
}

public func groups(_ all: [Interface]) -> [GroupKey: [Interface]] {
    Dictionary(grouping: all) { GroupKey(of: $0) }
}
