import Testing

@testable import ClickerKit

@Test func aMouseWithTwoKeyboardInterfacesIsOneThing() {
    let mouse = [interface(1, primary: mousePrimary), interface(2), interface(3)]
    let found = groups(mouse)
    #expect(found.count == 1)
    #expect(found[clickerKey]?.map(\.registryID) == [1, 2, 3])
}

@Test func aClickerWithTwoInterfacesIsOneThing() {
    let found = groups([interface(1), interface(2, primary: consumerPrimary), laptop])
    #expect(found.count == 2)
    #expect(found[clickerKey]?.count == 2)
    #expect(found[laptopKey] == [laptop])
}

@Test(arguments: [
    interface(2, vendor: 0x3333), interface(2, product: 0x3333), interface(2, location: 2),
    interface(2, location: nil), interface(2, transport: "Bluetooth"), interface(2, transport: nil),
])
func anyDifferenceMakesAnotherThing(other: Interface) {
    #expect(groups([clicker, other]).count == 2)
}

@Test func interfacesWithoutALocationGoTogether() {
    let found = groups([interface(1, location: nil), interface(2, location: nil)])
    #expect(found.count == 1)
    #expect(found.keys.first?.location == nil)
}

@Test func theProductNameDoesNotGroup() {
    #expect(groups([interface(1, name: "A"), interface(2, name: "B")]).count == 1)
}

@Test func twoIdenticalClickersWithoutALocationBecomeOneGroup() {
    let found = groups([interface(1, location: nil), interface(2, location: nil)])
    #expect(found.values.first?.map(InterfaceShape.init) == [InterfaceShape(of: clicker), InterfaceShape(of: clicker)])
}

@Test func aShapeSurvivesAReplug() {
    #expect(InterfaceShape(of: clicker) == InterfaceShape(of: interface(9, location: 7, name: "other")))
    #expect(InterfaceShape(of: clicker) == InterfaceShape(of: interface(9, elements: [key(0x4E)])))
}

@Test(arguments: [
    interface(1, primary: consumerPrimary), interface(1, primary: nil),
    interface(1, usages: [keyboardPrimary, consumerPrimary]), interface(1, descriptor: "other keys"),
    interface(1, descriptor: nil),
])
func anotherDescriptionIsAnotherShape(other: Interface) {
    #expect(InterfaceShape(of: clicker) != InterfaceShape(of: other))
}
