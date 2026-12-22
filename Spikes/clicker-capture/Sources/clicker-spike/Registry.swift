import ClickerKit
import CryptoKit
import Foundation
import IOKit
import IOKit.hid

/// The HID devices as the I/O Registry has them. Only registry properties are read, one by one and never
/// the serial number: asking an `IOHIDDevice` for its elements would connect to the device, which can
/// prompt for a permission.
struct SystemRegistry: DeviceRegistry {
    func interfaces() -> [Interface] {
        entries().compactMap { entry in
            defer { IOObjectRelease(entry) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { return nil }
            let number = { (key: String) in property(entry, key) as? Int }
            return Interface(
                registryID: id, vendor: number(kIOHIDVendorIDKey), product: number(kIOHIDProductIDKey),
                location: number(kIOHIDLocationIDKey), transport: property(entry, kIOHIDTransportKey) as? String,
                builtIn: (property(entry, kIOHIDBuiltInKey) as? NSNumber)?.boolValue ?? false,
                heldByOther: isHeldByOther(clients(under: entry), ownPID: getpid()),
                primary: usage(number(kIOHIDPrimaryUsagePageKey), number(kIOHIDPrimaryUsageKey)),
                usages: (property(entry, kIOHIDDeviceUsagePairsKey) as? [[String: Any]] ?? []).compactMap {
                    usage($0[kIOHIDDeviceUsagePageKey] as? Int, $0[kIOHIDDeviceUsageKey] as? Int)
                },
                elements: elements(property(entry, kIOHIDElementKey)),
                descriptor: (property(entry, kIOHIDReportDescriptorKey) as? Data).map(digest),
                name: property(entry, kIOHIDProductKey) as? String)
        }
    }

    func clients(of interface: UInt64) -> [DeviceClient] {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(interface))
        guard entry != IO_OBJECT_NULL else { return [] }
        defer { IOObjectRelease(entry) }
        return clients(under: entry)
    }

    /// How many device clients this process has.
    func clientCount(ofProcess pid: Int32) -> Int {
        entries().reduce(0) { count, entry in
            defer { IOObjectRelease(entry) }
            return count + clients(under: entry).count { $0.pid == pid }
        }
    }

    /// Each has to be released.
    private func entries() -> [io_registry_entry_t] {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching(kIOHIDDeviceKey)
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        return all(iterator)
    }

    private func all(_ iterator: io_iterator_t) -> [io_registry_entry_t] {
        defer { IOObjectRelease(iterator) }
        return Array(sequence(state: iterator) { iterator in
            let next = IOIteratorNext(iterator)
            return next == IO_OBJECT_NULL ? nil : next
        })
    }

    private func clients(under entry: io_registry_entry_t) -> [DeviceClient] {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &iterator) == KERN_SUCCESS else { return [] }
        return all(iterator).compactMap { child in
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOHIDLibUserClient") != 0 else { return nil }
            let state = property(child, "DebugState") as? [String: Any]
            return DeviceClient(
                creator: property(child, "IOUserClientCreator") as? String, options: state?["ClientOptions"] as? Int,
                opened: state?["ClientOpened"] as? Bool, shutOut: state?["ClientSeized"] as? Bool)
        }
    }

    private func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func usage(_ page: Int?, _ id: Int?) -> Usage? {
        guard let page, let id else { return nil }
        return Usage(page: UInt32(truncatingIfNeeded: page), id: UInt32(truncatingIfNeeded: id))
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Every usage of the element list, once. On macOS 26.7 it names collections and reports only, not the
    /// single keys.
    private func elements(_ tree: Any?) -> [Usage] {
        var found: Set<Usage> = []
        var pending = tree as? [[String: Any]] ?? []
        while let element = pending.popLast() {
            if let usage = usage(element[kIOHIDElementUsagePageKey] as? Int, element[kIOHIDElementUsageKey] as? Int) {
                found.insert(usage)
            }
            pending += element[kIOHIDElementKey] as? [[String: Any]] ?? []
        }
        return found.sorted { ($0.page, $0.id) < ($1.page, $1.id) }
    }
}

/// When the process with this id started. Nil if there is none.
func processStart(_ pid: Int32) -> Date? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let start = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
}

/// Whether a key mapping is set for these devices. Read-only. Nil if none of them answered.
func readMappingSet(vendor: Int?, product: Int?) -> Bool? {
    guard let vendor, let product else { return nil }
    let hidutil = Process()
    hidutil.executableURL = URL(filePath: "/usr/bin/hidutil")
    hidutil.arguments = [
        "property", "--matching", "{\"VendorID\":\(vendor),\"ProductID\":\(product)}", "--get", "UserKeyMapping",
    ]
    let output = Pipe()
    hidutil.standardOutput = output
    hidutil.standardError = FileHandle.nullDevice
    hidutil.standardInput = FileHandle.nullDevice
    guard (try? hidutil.run()) != nil, let data = try? output.fileHandleForReading.readToEnd() else { return nil }
    hidutil.waitUntilExit()
    return hidutil.terminationStatus == 0 ? mappingIsSet(String(decoding: data, as: UTF8.self)) : nil
}
