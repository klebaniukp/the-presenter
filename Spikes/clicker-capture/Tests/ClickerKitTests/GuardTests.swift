import Testing

@testable import ClickerKit

struct GuardCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var profileUsed = profile()
    var devices: [Interface] = [clicker, laptop]
    var proof: GroupKey? = laptopKey
    var confirmed: ClickerKit.Confirmation? = .pressed(by: 1)
    /// Nil: allowed, and `captured` is what may be seized.
    var refusal: Refusal?
    var captured: [UInt64] = []
}

private func expect(_ test: GuardCase) {
    let result = Result { () throws(Refusal) -> [Interface] in
        try mayCapture(
            profile: test.profileUsed, all: test.devices, proof: test.proof, confirmed: test.confirmed)
    }
    switch result {
    case .success(let interfaces):
        #expect(test.refusal == nil)
        #expect(interfaces.map(\.registryID) == test.captured)
    case .failure(let refusal):
        #expect(refusal == test.refusal)
    }
}

/// The receiver that also carries the keyboard the owner typed on.
private let dongleKeyboard = interface(3, elements: [key(0x0A), key(0x12), key(0x28)])
private let mouse = interface(4, primary: mousePrimary)
private let bothSenders = [clicker, consumerInterface()]
private let virtualKeyboard = interface(50, vendor: 5, product: 6, location: nil, transport: "Virtual")
private let bareKeyboard = interface(51, vendor: 5, product: 6, location: nil, transport: nil)

@Test(arguments: [
    GuardCase(testDescription: "built in", devices: [interface(1, builtIn: true), laptop], refusal: .builtIn),
    GuardCase(
        testDescription: "built in on the second interface only",
        devices: [clicker, interface(2, builtIn: true), laptop], refusal: .builtIn),
    GuardCase(
        testDescription: "built in on an earlier interface only",
        devices: [interface(2, builtIn: true), clicker, laptop], refusal: .builtIn),
    GuardCase(
        testDescription: "the built-in keyboard, vendor absent",
        profileUsed: profile(vendor: nil, product: nil, transport: "FIFO"),
        devices: [interface(1, vendor: nil, product: nil, transport: "FIFO", builtIn: true)], refusal: .builtIn),
    GuardCase(
        testDescription: "built in although it says USB, vendor absent",
        profileUsed: profile(vendor: nil),
        devices: [interface(1, vendor: nil, builtIn: true), laptop], refusal: .builtIn),
    GuardCase(
        testDescription: "one of two matches is built in",
        devices: [clicker, interface(2, location: 2, builtIn: true), laptop], refusal: .builtIn),
    GuardCase(
        testDescription: "touchpad as primary usage",
        devices: [clicker, interface(2, primary: touchPadUsage), laptop], refusal: .touchpad),
    GuardCase(
        testDescription: "touchpad among the usages",
        devices: [interface(1, usages: [keyboardPrimary, touchPadUsage]), laptop], refusal: .touchpad),
    GuardCase(
        testDescription: "touchpad among the elements",
        devices: [interface(1, elements: clickerChords + [touchPadUsage]), laptop], refusal: .touchpad),
    GuardCase(
        testDescription: "a press from the mouse interface", profileUsed: profile(senders: [clicker, mouse]),
        devices: [clicker, mouse, laptop], refusal: .pointerOnly),
    GuardCase(
        testDescription: "a pointer sent the press",
        profileUsed: profile(senders: [interface(1, primary: pointerPrimary)]),
        devices: [interface(1, primary: pointerPrimary), laptop], refusal: .pointerOnly),
    GuardCase(
        testDescription: "a learned press is a mouse button",
        profileUsed: profile(mapping: [pageDown: .next, Chord(usage: Usage(page: 0x09, id: 1)): .black]),
        refusal: .pointerOnly),
    GuardCase(
        testDescription: "hold sends a mouse button",
        profileUsed: profile(holdNext: [Chord(usage: Usage(page: 0x09, id: 2))]), refusal: .pointerOnly),
    GuardCase(testDescription: "no keyboard proof", proof: nil, refusal: .noKeyboardProof),
    GuardCase(testDescription: "the proven keyboard is gone", devices: [clicker], refusal: .noKeyboardProof),
    GuardCase(
        testDescription: "a virtual proof", devices: [clicker, virtualKeyboard],
        proof: GroupKey(of: virtualKeyboard), refusal: .virtualKeyboard),
    GuardCase(
        testDescription: "a proof without a transport", devices: [clicker, bareKeyboard],
        proof: GroupKey(of: bareKeyboard), refusal: .virtualKeyboard),
    GuardCase(
        testDescription: "a receiver shared with the proven keyboard",
        devices: [clicker, dongleKeyboard, laptop], proof: clickerKey, refusal: .isYourKeyboard),
    GuardCase(
        testDescription: "the proven keyboard is one of two matches",
        devices: [clicker, interface(2, location: 2)], proof: GroupKey(of: interface(2, location: 2)),
        refusal: .isYourKeyboard),
    GuardCase(
        testDescription: "held by another", devices: [interface(1, heldByOther: true), laptop], refusal: .heldByOther),
    GuardCase(
        testDescription: "held by another on a second interface",
        devices: [clicker, consumerInterface(heldByOther: true), laptop], refusal: .heldByOther),
    GuardCase(testDescription: "not pressed", confirmed: nil, refusal: .notConfirmed),
    GuardCase(testDescription: "the press came from the laptop", confirmed: .pressed(by: 100), refusal: .notConfirmed),
    GuardCase(testDescription: "the press came from nowhere", confirmed: .pressed(by: 55), refusal: .notConfirmed),
    GuardCase(
        testDescription: "the press came from an interface that sent nothing while learning",
        devices: [clicker, consumerInterface(), laptop], confirmed: .pressed(by: 2), refusal: .notConfirmed),
    GuardCase(
        testDescription: "returned with a foreign shape",
        confirmed: .returned(InterfaceShape(of: consumerInterface())), refusal: .notConfirmed),
    GuardCase(testDescription: "the clicker is not there", devices: [laptop], refusal: .notConfirmed),
    GuardCase(testDescription: "nothing learned", profileUsed: profile(mapping: [:]), refusal: .notConfirmed),
    GuardCase(testDescription: "no sender", profileUsed: profile(senders: []), refusal: .notConfirmed),
    GuardCase(
        testDescription: "one of two senders is missing", profileUsed: profile(senders: bothSenders),
        refusal: .interfaceMissing),
    GuardCase(
        testDescription: "returned, but the clicker is not there", devices: [laptop],
        confirmed: .returned(InterfaceShape(of: clicker)), refusal: .interfaceMissing),
    GuardCase(
        testDescription: "a sender describes itself differently now",
        devices: [interface(1, elements: [key(0x4E)]), laptop],
        confirmed: .returned(InterfaceShape(of: clicker)), refusal: .interfaceMissing),
    GuardCase(
        testDescription: "two interfaces with the shape of a sender",
        devices: [clicker, interface(2), laptop], refusal: .interfaceUnclear),
    GuardCase(
        testDescription: "two identical clickers without a location",
        devices: [interface(1, location: nil), interface(2, location: nil), laptop], refusal: .interfaceUnclear),
    GuardCase(
        testDescription: "two matches", devices: [clicker, interface(2, location: 2), laptop], refusal: .ambiguous),
    GuardCase(
        testDescription: "two matches, one without a location",
        devices: [clicker, interface(2, location: nil), laptop], refusal: .ambiguous),
])
func refused(_ test: GuardCase) {
    expect(test)
}

@Test(arguments: [
    "FIFO", "SPI", "Virtual", "I2C", "AID", "", nil,
])
func onlyUSBAndBluetoothAreAllowed(transport: String?) {
    expect(
        GuardCase(
            testDescription: "transport", profileUsed: profile(transport: transport),
            devices: [interface(1, transport: transport), laptop], refusal: .transport))
}

@Test(arguments: ["USB", "usb", "Bluetooth", "BluetoothLowEnergy", "Bluetooth Low Energy"])
func anExternalClickerIsAccepted(transport: String) {
    expect(
        GuardCase(
            testDescription: "accepted", profileUsed: profile(transport: transport),
            devices: [interface(1, transport: transport), laptop], captured: [1]))
}

@Test(arguments: [
    GuardCase(
        testDescription: "a clicker without a location",
        devices: [interface(1, location: nil), laptop], captured: [1]),
    GuardCase(
        testDescription: "the same clicker at another location",
        devices: [interface(8, location: 5), laptop], confirmed: .pressed(by: 8), captured: [8]),
    GuardCase(
        testDescription: "two senders", profileUsed: profile(senders: bothSenders),
        devices: [consumerInterface(), clicker, laptop], captured: [1, 2]),
    GuardCase(
        testDescription: "a second interface that declares a learned usage but sent nothing",
        devices: [clicker, interface(2, elements: clickerChords + [key(0x29)]), laptop], captured: [1]),
    GuardCase(
        testDescription: "a mouse that sent nothing", devices: [clicker, mouse, laptop], captured: [1]),
    GuardCase(
        testDescription: "returned", confirmed: .returned(InterfaceShape(of: clicker)), captured: [1]),
    GuardCase(
        testDescription: "a built-in keyboard without a transport proves",
        devices: [clicker, interface(52, vendor: 5, location: nil, transport: nil, builtIn: true)],
        proof: GroupKey(vendor: 5, product: 0x2222, location: nil, transport: nil), captured: [1]),
    GuardCase(
        testDescription: "another device is held",
        devices: [clicker, interface(60, vendor: 9, heldByOther: true), laptop], captured: [1]),
    GuardCase(
        testDescription: "the product name is not trusted",
        devices: [interface(1, name: "Apple Internal Keyboard / Trackpad"), laptop], captured: [1]),
])
func captured(_ test: GuardCase) {
    expect(test)
}

@Test(arguments: [
    ([laptop], Refusal?.some(.builtIn)),
    ([clicker], nil),
    ([], .transport),
    ([interface(1, transport: "Virtual")], .transport),
    ([interface(1, primary: touchPadUsage)], .touchpad),
    ([interface(1, transport: "FIFO", primary: touchPadUsage)], .transport),
    ([interface(1, transport: "FIFO", builtIn: true, primary: touchPadUsage)], .builtIn),
])
func aGroupAloneCanBeRuledOut(group: [Interface], expected: Refusal?) {
    #expect(deviceRefusal(group) == expected)
}

private let other = GroupKey(vendor: 7, product: 8, location: 3, transport: "Bluetooth")

private func typed(_ group: GroupKey, _ ids: UInt32...) -> [(GroupKey, Usage)] {
    ids.map { (group, key($0)) }
}

struct ProofCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let typed: [(GroupKey, Usage)]
    var expected: GroupKey?
}

@Test(arguments: [
    ProofCase(testDescription: "one group", typed: typed(laptopKey, 0x0A, 0x12, 0x28), expected: laptopKey),
    ProofCase(
        testDescription: "a mistake first", typed: typed(laptopKey, 0x28, 0x0A, 0x0A, 0x12, 0x28), expected: laptopKey),
    ProofCase(
        testDescription: "a clicker's Return beside it",
        typed: typed(other, 0x28) + typed(laptopKey, 0x0A, 0x12, 0x28), expected: laptopKey),
    ProofCase(
        testDescription: "two groups",
        typed: typed(laptopKey, 0x0A, 0x12, 0x28) + typed(other, 0x0A, 0x12, 0x28)),
    ProofCase(testDescription: "no Return", typed: typed(laptopKey, 0x0A, 0x12)),
    ProofCase(testDescription: "wrong order", typed: typed(laptopKey, 0x12, 0x0A, 0x28)),
    ProofCase(testDescription: "spread over two groups", typed: typed(laptopKey, 0x0A, 0x12) + typed(other, 0x28)),
    ProofCase(
        testDescription: "another usage page",
        typed: [0x0A, 0x12, 0x28].map { (laptopKey, consumer($0)) }),
    ProofCase(testDescription: "nothing", typed: []),
])
func theKeyboardProof(_ test: ProofCase) {
    #expect(keyboardProof(test.typed) == test.expected)
}
