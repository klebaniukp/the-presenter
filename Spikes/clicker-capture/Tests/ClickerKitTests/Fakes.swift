// Made-up devices: the vendor and product numbers mean nothing.
import Foundation

@testable import ClickerKit

func key(_ id: UInt32) -> Usage { Usage(page: Usage.keyboardPage, id: id) }
func consumer(_ id: UInt32) -> Usage { Usage(page: Usage.consumerPage, id: id) }

let keyboardPrimary = Usage(page: 0x01, id: 0x06)
let mousePrimary = Usage(page: 0x01, id: 0x02)
let pointerPrimary = Usage(page: 0x01, id: 0x01)
let consumerPrimary = Usage(page: 0x0C, id: 0x01)
let touchPadUsage = Usage(page: 0x0D, id: 0x05)

let pageDown = Chord(usage: key(0x4E))
let pageUp = Chord(usage: key(0x4B))
let blackKey = Chord(usage: key(0x05))
let escapeKey = Chord(usage: key(0x29))
let f5Key = Chord(usage: key(0x3E))
let clickerChords = [pageDown.usage, pageUp.usage, blackKey.usage]

func interface(
    _ id: UInt64, vendor: Int? = 0x1111, product: Int? = 0x2222, location: Int? = 1, transport: String? = "USB",
    builtIn: Bool = false, heldByOther: Bool = false, primary: Usage? = keyboardPrimary,
    usages: [Usage] = [keyboardPrimary], elements: [Usage] = clickerChords, name: String? = nil
) -> Interface {
    Interface(
        registryID: id, vendor: vendor, product: product, location: location, transport: transport,
        builtIn: builtIn, heldByOther: heldByOther, primary: primary, usages: usages, elements: elements,
        name: name)
}

/// The owner's laptop keyboard.
let laptop = interface(100, vendor: 0x0001, product: 0x0002, location: 9, transport: "FIFO", builtIn: true)
let laptopKey = GroupKey(of: laptop)
let clicker = interface(1)
let clickerKey = GroupKey(of: clicker)

/// The clicker's second interface: consumer keys.
func consumerInterface(_ id: UInt64 = 2, location: Int? = 1, heldByOther: Bool = false) -> Interface {
    interface(
        id, location: location, heldByOther: heldByOther, primary: consumerPrimary, usages: [consumerPrimary],
        elements: [consumer(0xB5), consumer(0xB6)])
}

let mapping: [Chord: Action] = [pageDown: .next, pageUp: .previous, blackKey: .black]

func profile(
    vendor: Int? = 0x1111, product: Int? = 0x2222, transport: String? = "USB", mapping: [Chord: Action] = mapping,
    holdNext: [Chord] = [], senders: [Interface] = [clicker]
) -> Profile {
    Profile(
        alias: "C1", vendor: vendor, product: product, transport: transport, mapping: mapping, holdNext: holdNext,
        senders: Set(senders.map(InterfaceShape.init)))
}

/// The records of one exit run that started at `time` and ended up in `state`, in the order of writing.
func exitRun(
    _ route: String, _ state: ExitRunState = .passed, run: String? = nil, clicker: String = "C1",
    transport: String = "USB", env: String = "none", at time: Double = 10, text: String = ""
) -> [Record] {
    let condition = Condition(clicker: clicker, transport: transport, route: route, env: env)
    let id = run ?? "\(clicker)-\(route.replacing("/", with: "-"))-\(transport)-\(env)-\(Int(time))"
    func record(
        _ offset: Double, tool: Bool? = nil, owner: Bool? = nil, fired: Exit? = nil, flag: String? = nil,
        note: String = ""
    ) -> Record {
        Record(
            time: Date(timeIntervalSince1970: time + offset), row: "0", run: id, condition: condition, tool: tool,
            owner: owner, fired: fired, numbers: flag.map { [$0: 1] } ?? [:], note: note)
    }
    var records = [record(0, flag: Record.startedKey)]
    if state != .notMeasured { records.append(record(0.1, flag: Record.seenAtStartKey)) }
    if state != .noEnd { records.append(record(0.2, fired: .time)) }
    if state == .passed || state == .failed {
        records += [record(1, tool: state == .passed), record(1, owner: true, note: text)]
    }
    return records
}
