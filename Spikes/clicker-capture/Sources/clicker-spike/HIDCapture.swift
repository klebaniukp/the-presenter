import ClickerKit
import Foundation
import IOKit
import IOKit.hid
import SpikeRun

/// Opens and closes devices for `CaptureSession`, which decides all of it. The only file that opens one.
///
/// Unchecked: everything is touched on the capture queue only, where the callbacks also run.
final class HIDCapture: LiveDevices, @unchecked Sendable {
    private final class Device {
        let ref: IOHIDDevice
        let id: UInt64
        unowned let owner: HIDCapture
        var isActive = false

        init(_ ref: IOHIDDevice, id: UInt64, owner: HIDCapture) {
            self.ref = ref
            self.id = id
            self.owner = owner
        }
    }

    private let queue: DispatchQueue
    private var devices: [UInt64: Device] = [:]
    private var manager: IOHIDManager?
    private var changeIsPending = false
    private var onEvent: (KeyEvent, UInt64) -> Void = { _, _ in }
    private var onChange: () -> Void = {}

    init(queue: DispatchQueue) { self.queue = queue }

    // MARK: Devices

    /// The one place that opens a device. Exclusively only for a permit, which only the guard's answer
    /// makes; `openOptions` keeps the option out of every shared open.
    func open(_ request: OpenRequest) -> OpenFailure? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(request.interface))
        guard service != IO_OBJECT_NULL else { return .noDevice }
        defer { IOObjectRelease(service) }
        guard devices[request.interface] == nil, let ref = IOHIDDeviceCreate(kCFAllocatorDefault, service) else {
            return .noDevice
        }
        let device = Device(ref, id: request.interface, owner: self)
        devices[request.interface] = device
        let options = openOptions(request, seize: IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        let result = IOHIDDeviceOpen(ref, options)
        guard result == kIOReturnSuccess else { return OpenFailure(code: UInt32(bitPattern: result)) }

        let context = Unmanaged.passUnretained(device).toOpaque()
        IOHIDDeviceRegisterInputValueCallback(ref, received, context)
        IOHIDDeviceSetDispatchQueue(ref, queue)
        // Holds the device, and with it the context, until no callback can come any more.
        IOHIDDeviceSetCancelHandler(ref) { withExtendedLifetime(device) {} }
        device.isActive = true
        IOHIDDeviceActivate(ref)
        return nil
    }

    /// Also after a failed open. If the client is not open, dropping the reference disconnects it.
    func close(_ interface: UInt64) {
        guard let device = devices.removeValue(forKey: interface) else { return }
        IOHIDDeviceClose(device.ref, IOOptionBits(kIOHIDOptionsTypeNone))
        if device.isActive { IOHIDDeviceCancel(device.ref) }
    }

    private let received: IOHIDValueCallback = { context, _, _, value in
        let now = mach_absolute_time()
        guard let context, IOHIDValueGetLength(value) <= MemoryLayout<CFIndex>.size else { return }
        let device = Unmanaged<Device>.fromOpaque(context).takeUnretainedValue()
        let element = IOHIDValueGetElement(value)
        let usage = Usage(page: IOHIDElementGetUsagePage(element), id: IOHIDElementGetUsage(element))
        device.owner.onEvent(
            KeyEvent(
                interface: device.id, usage: usage, value: IOHIDValueGetIntegerValue(value),
                ticks: IOHIDValueGetTimeStamp(value)), now)
    }

    // MARK: Arrivals and removals

    /// Reports key events and changes from now on. The manager is never opened and its devices are not
    /// ours: it only tells that something was connected or has gone.
    func start(onEvent: @escaping (KeyEvent, UInt64) -> Void, onChange: @escaping () -> Void) {
        self.onEvent = onEvent
        self.onChange = onChange
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        IOHIDManagerSetDeviceMatching(manager, nil)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, changed, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, changed, context)
        IOHIDManagerSetDispatchQueue(manager, queue)
        IOHIDManagerActivate(manager)
        self.manager = manager
    }

    /// Several callbacks at once make one reading of the registry.
    private let changed: IOHIDDeviceCallback = { context, _, _, _ in
        guard let context else { return }
        let capture = Unmanaged<HIDCapture>.fromOpaque(context).takeUnretainedValue()
        guard !capture.changeIsPending else { return }
        capture.changeIsPending = true
        capture.queue.async {
            capture.changeIsPending = false
            capture.onChange()
        }
    }
}
