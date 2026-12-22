import ClickerKit
import CoreGraphics
import Foundation
import SpikeRun

/// The event tap of a run. The only file that creates one; `CaptureSession` decides whether and which.
///
/// Unchecked: `port` and `source` are touched on the capture queue only, where a tap is created and removed.
/// `context` is set before the tap exists and is read by its callback, on the tap's own thread.
final class EventTap: EventTapping, @unchecked Sendable {
    private final class Context {
        let watcher: TapWatcher
        let disabled: @Sendable (String) -> Void
        let timebase: mach_timebase_info_data_t

        init(_ watcher: TapWatcher, disabled: @escaping @Sendable (String) -> Void) {
            self.watcher = watcher
            self.disabled = disabled
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            self.timebase = timebase
        }
    }

    private let exits: SystemExits
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var request = TapRequest.listening
    /// Never dropped: a callback may still be running when the tap is removed.
    private var context: Context?

    init(_ exits: SystemExits) { self.exits = exits }

    /// The one place that creates a tap. It can discard events only for a permit, which only the guard's
    /// answer makes. Without the permission the system would show a dialog; `preflight` has checked it.
    func create(
        _ request: TapRequest, _ watcher: TapWatcher, disabled: @escaping @Sendable (String) -> Void
    ) -> Bool {
        guard context == nil, let loop = exits.tapLoop else { return false }
        let context = Context(watcher, disabled: disabled)
        self.context = context
        self.request = request
        let keys = CGEventMask(1) << CGEventType.keyDown.rawValue | CGEventMask(1) << CGEventType.keyUp.rawValue
        port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: option(request), eventsOfInterest: keys,
            callback: received, userInfo: Unmanaged.passUnretained(context).toOpaque())
        guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            remove()
            return false
        }
        self.source = source
        // The system enables a tap when it creates it. Nothing here ever does.
        CFRunLoopAddSource(loop, source, .commonModes)
        return true
    }

    func remove() {
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source { CFRunLoopSourceInvalidate(source) }
        port = nil
        source = nil
    }

    func isListed() -> Bool {
        eventTaps(ofProcess: getpid())?.contains { $0.enabled && $0.options == option(request) } ?? false
    }

    private func option(_ request: TapRequest) -> CGEventTapOptions {
        tapOption(request, listening: .listenOnly, discarding: .defaultTap)
    }

    /// Waits 20 ms at most, and only in a tap that can discard events; `TapWatcher.passes` sees to both.
    private let received: CGEventTapCallBack = { _, type, event, context in
        let unchanged = Unmanaged.passUnretained(event)
        guard let context else { return unchanged }
        let owner = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
        switch type {
        case .tapDisabledByTimeout: owner.disabled("it was too slow")
        case .tapDisabledByUserInput: owner.disabled("by user input")
        case .keyDown, .keyUp:
            let key = TapEvent(
                keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)), edge: type == .keyDown ? .down : .up,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                modifiers: modifierUsages(flags: event.flags.rawValue),
                at: eventSeconds(
                    event.timestamp, nowTicks: mach_absolute_time(), numer: owner.timebase.numer,
                    denom: owner.timebase.denom))
            return owner.watcher.passes(key) ? unchanged : nil
        default: break
        }
        return unchanged
    }
}

/// The event taps of a process. Creates none. Nil: the list cannot be read.
func eventTaps(ofProcess pid: Int32) -> [CGEventTapInformation]? {
    var count: UInt32 = 0
    guard CGGetEventTapList(0, nil, &count) == .success else { return nil }
    // Some more, in case one was just added.
    var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count) + 16)
    guard CGGetEventTapList(UInt32(list.count), &list, &count) == .success else { return nil }
    return list.prefix(Int(count)).filter { $0.tappingProcess == pid }
}
