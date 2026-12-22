import EngineKitTesting
import Foundation
import os
import Testing
@testable import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name

private let next = AppleEvent(name: "show next", eventClass: "Kntc", eventID: "next")
private let missingApp = "app.presenter.does.not.exist"

@Test(arguments: [
    (-1712, .timeout), (-600, .notRunning), (-1743, .notPermitted), (-1744, .needsConsent), (-1728, .other),
] as [(Int, AEFailure.Kind)])
func errorCodesMapToKinds(code: Int, kind: AEFailure.Kind) {
    let failure = AEFailure(code: code)
    #expect(failure.kind == kind)
    #expect(failure.code == code)
    #expect(!failure.message.isEmpty)
}

@Test func normalReply() throws {
    let sender = FakeSender { _ in .reply(.int(3)) }
    let measured = sender.measure(next)
    #expect(try measured.result.get() == .int(3))
    #expect(measured.sample.command == "show next")
    #expect(measured.sample.failure == nil)
    #expect(sender.sent == [next])
}

@Test func slowReplyIsMeasured() throws {
    let sender = FakeSender { _ in .reply(.none, after: .milliseconds(30)) }
    let measured = sender.measure(next, timeout: .seconds(5))
    #expect(measured.sample.failure == nil)
    #expect(measured.sample.reply >= .milliseconds(30))
}

@Test func timedOutCommandIsSentExactlyOnce() {
    let sender = FakeSender { _ in .timeOut }
    let measured = sender.measure(next, timeout: .milliseconds(20))
    #expect(measured.sample.failure?.kind == .timeout)
    #expect(measured.sample.reply >= .milliseconds(20))
    #expect(sender.sent.count == 1)
}

@Test func replySlowerThanTheTimeoutIsATimeoutSentOnce() {
    let sender = FakeSender { _ in .reply(.none, after: .seconds(60)) }
    #expect(sender.measure(next, timeout: .milliseconds(20)).sample.failure?.kind == .timeout)
    #expect(sender.sent.count == 1)
}

@Test func failureIsReportedAndSentOnce() {
    let failure = AEFailure(code: -1728, message: "no such slide")
    let sender = FakeSender { _ in .fail(failure) }
    let measured = sender.measure(next)
    #expect(measured.sample.failure == failure)
    #expect(throws: failure) { try measured.result.get() }
    #expect(sender.sent.count == 1)
}

/// Sends a real event. The target closure runs on the sender's queue directly before the send.
@Test @MainActor func realSendToAMissingAppIsNotRunningAndOffTheMainThread() {
    let threads = OSAllocatedUnfairLock(initialState: [Bool]())
    let sender = AppleEventSender(label: missingApp) { () throws(AEFailure) in
        let isMain = Thread.isMainThread
        threads.withLock { $0.append(isMain) }
        return NSAppleEventDescriptor(bundleIdentifier: missingApp)
    }
    #expect(Thread.isMainThread)
    #expect(sender.measure(next).sample.failure?.kind == .notRunning)
    #expect(threads.withLock { $0 } == [false])
}

@Test func publicSenderReportsAMissingAppAsNotRunning() {
    #expect(AppleEventSender(bundleIdentifier: missingApp).measure(next).sample.failure?.kind == .notRunning)
}

@Test func onlyProbeMayPromptForConsent() {
    let doNotPrompt: UInt = 0x0002_0000
    let normal = AppleEventSender.options(mayPromptForConsent: false)
    #expect(normal.rawValue & doNotPrompt == doNotPrompt)
    #expect(normal.contains([.waitForReply, .neverInteract]))
    let asking = AppleEventSender.options(mayPromptForConsent: true)
    #expect(asking.rawValue & doNotPrompt == 0)
    #expect(asking.contains([.waitForReply, .neverInteract]))
}

@Test(arguments: [(.seconds(2), 2), (.zero, 1.0 / 60), (.seconds(-1), 1.0 / 60)] as [(Duration, Double)])
func timeoutNeverBecomesASpecialValue(timeout: Duration, seconds: Double) {
    #expect(AppleEventSender.interval(timeout) == seconds)
}

@Test func errorInsideTheReplyIsAFailure() throws {
    let reply = try next.descriptor(target: .null())
    reply.setParam(NSAppleEventDescriptor(int32: -1728), forKeyword: try fourCharCode("errn"))
    reply.setParam(NSAppleEventDescriptor(string: "no such slide"), forKeyword: try fourCharCode("errs"))
    #expect(throws: AEFailure(code: -1728, message: "no such slide")) { try AppleEventSender.value(ofReply: reply) }
}

@Test func replyWithoutAResultIsNone() throws {
    #expect(try AppleEventSender.value(ofReply: next.descriptor(target: .null())) == .none)
}
