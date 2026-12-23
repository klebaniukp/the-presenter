import Foundation
import os
import Testing
@testable import ShowSetup

// No test here reaches the network: `StubProtocol` takes every request of the session, whatever its address is, and
// answers it from the script of the test.

/// One thing that the server does.
private enum Step: Sendable {
    case respond(Int, headers: [String: String] = [:], from: String? = nil) // nil: the address that was asked
    case plainResponse // not an HTTP one
    case data(Data)
    case finish
    case fail(any Error)
    case redirect(String)
}

private struct Script: Sendable {
    var routes: [String: [Step]] // by the address that is asked
    var asked: [String] = []
}

private final class StubProtocol: URLProtocol {
    /// By the first part of the path, which is one test's own.
    static let scripts = OSAllocatedUnfairLock<[String: Script]>(initialState: [:])

    static func key(_ url: URL) -> String { url.pathComponents.dropFirst().first ?? "" }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let steps = Self.scripts.withLock { scripts -> [Step]? in
            scripts[Self.key(url)]?.asked.append(url.absoluteString)
            return scripts[Self.key(url)]?.routes[url.absoluteString]
        }
        for step in steps ?? [.fail(URLError(.unsupportedURL))] { take(step, at: url) }
    }

    private func take(_ step: Step, at url: URL) {
        switch step {
        case .respond(let status, let headers, let from):
            let answer = HTTPURLResponse(url: from.flatMap(URL.init(string:)) ?? url, statusCode: status,
                                         httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        case .plainResponse:
            let answer = URLResponse(url: url, mimeType: nil, expectedContentLength: -1, textEncodingName: nil)
            client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        case .data(let data):
            client?.urlProtocol(self, didLoad: data)
        case .finish:
            client?.urlProtocolDidFinishLoading(self)
        case .fail(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .redirect(let target):
            let answer = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                         headerFields: ["Location": target])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: answer)
        }
    }
}

/// One test's addresses, its script and a folder for what it downloads.
private final class Server {
    let id = UUID().uuidString
    let folder: URL

    var file: URL { folder.appendingPathComponent("package.zip", isDirectory: false) }
    var address: URL { URL(string: path("a"))! }
    var asked: [String] {
        let id = id
        return StubProtocol.scripts.withLock { $0[id]?.asked ?? [] }
    }

    init() throws { folder = try temporaryFolder() }

    deinit {
        let id = id
        StubProtocol.scripts.withLock { $0[id] = nil }
        try? FileManager.default.removeItem(at: folder)
    }

    func path(_ name: String, scheme: String = "https", host: String = "download.microsoft.com") -> String {
        "\(scheme)://\(host)/\(id)/\(name)"
    }

    /// The first address does `steps`.
    func answers(_ steps: [Step], else others: [String: [Step]] = [:]) {
        let routes = others.merging([address.absoluteString: steps]) { $1 }
        let id = id
        StubProtocol.scripts.withLock { $0[id] = Script(routes: routes) }
    }

    func download(_ url: URL? = nil) async -> Result<Downloaded, DownloadFailure> {
        let downloader = WebDownloader(configure: { $0.protocolClasses = [StubProtocol.self] })
        do {
            return .success(try await downloader.download(url ?? address, to: file))
        } catch {
            return .failure(error)
        }
    }

    func content() throws -> Data { try Data(contentsOf: file) }
    var hasFile: Bool { FileManager.default.fileExists(atPath: file.path) }
}

@Test func theDownloadIsWrittenForItsOwnerAlone() async throws {
    let server = try Server()
    server.answers([.respond(200), .data(Data("ab".utf8)), .data(Data("cd".utf8)), .finish])
    #expect(await server.download() == .success(Downloaded(url: server.address, status: 200)))
    #expect(try server.content() == Data("abcd".utf8))
    let attributes = try FileManager.default.attributesOfItem(atPath: server.file.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    #expect(server.asked == [server.address.absoluteString])
}

@Test func anEmptyAnswerGivesAnEmptyFile() async throws {
    let server = try Server()
    server.answers([.respond(200), .finish])
    #expect(await server.download() == .success(Downloaded(url: server.address, status: 200)))
    #expect(try server.content() == Data())
}

@Test func anotherStatusIsRefusedAndNothingIsWritten() async throws {
    let server = try Server()
    server.answers([.respond(404), .data(Data("no".utf8)), .finish])
    #expect(await server.download() == .failure(.status(404)))
    #expect(!server.hasFile)
}

@Test func aLengthAboveTheLimitIsRefusedAndNothingIsWritten() async throws {
    let server = try Server()
    server.answers([.respond(200, headers: ["Content-Length": "\(AptosPackage.maximumBytes + 1)"]), .finish])
    #expect(await server.download() == .failure(.tooLarge))
    #expect(!server.hasFile)
}

@Test func moreBytesThanTheLimitStopTheDownloadWithoutALength() async throws {
    let server = try Server()
    let chunk = Step.data(Data(count: 1_000_000))
    server.answers([.respond(200)] + Array(repeating: chunk, count: AptosPackage.maximumBytes / 1_000_000 + 1)
        + [.finish])
    #expect(await server.download() == .failure(.tooLarge))
    let size = try? FileManager.default.attributesOfItem(atPath: server.file.path)[.size] as? Int
    #expect((size ?? 0) <= AptosPackage.maximumBytes)
}

@Test func aRedirectWithinTheHostIsFollowed() async throws {
    let server = try Server()
    let second = server.path("b")
    server.answers([.redirect(second)], else: [second: [.respond(200), .data(Data("b".utf8)), .finish]])
    let expected = Downloaded(url: try #require(URL(string: second)), status: 200)
    #expect(await server.download() == .success(expected))
    #expect(try server.content() == Data("b".utf8))
    #expect(server.asked == [server.address.absoluteString, second])
}

@Test func aRedirectToPlainHttpIsNotFollowed() async throws {
    let server = try Server()
    let second = server.path("b", scheme: "http")
    server.answers([.redirect(second)], else: [second: [.respond(200), .data(Data("b".utf8)), .finish]])
    #expect(await server.download() == .failure(.refusedAddress))
    #expect(server.asked == [server.address.absoluteString])
    #expect(!server.hasFile)
}

@Test func anAnswerFromAnotherAddressIsRefused() async throws {
    let server = try Server()
    server.answers([.respond(200, from: "https://example.invalid/x"), .data(Data("x".utf8)), .finish])
    #expect(await server.download() == .failure(.refusedAddress))
    #expect(!server.hasFile)
}

@Test func anAnswerThatIsNotHttpIsRefused() async throws {
    let server = try Server()
    server.answers([.plainResponse, .data(Data("x".utf8)), .finish])
    #expect(await server.download() == .failure(.refusedAddress))
    #expect(!server.hasFile)
}

@Test func aFileThatIsThereIsNotWrittenOver() async throws {
    let server = try Server()
    try Data("old".utf8).write(to: server.file)
    server.answers([.respond(200), .data(Data("new".utf8)), .finish])
    #expect(await server.download() == .failure(.notWritable))
    #expect(try server.content() == Data("old".utf8))
}

private let systemErrors: [(any Error, DownloadFailure)] = [
    (URLError(.notConnectedToInternet), .offline),
    (URLError(.timedOut), .timedOut),
    (URLError(.badServerResponse), .failed(URLError.Code.badServerResponse.rawValue)),
    (NSError(domain: "x.y", code: 7), .failed(7)),
]

@Test(arguments: systemErrors.indices)
func anErrorOfTheSystemIsNamed(_ row: Int) async throws {
    let server = try Server()
    let (error, failure) = systemErrors[row]
    server.answers([.fail(error)])
    #expect(await server.download() == .failure(failure))
    #expect(!server.hasFile)
}

@Test func anEndWithoutAnyAnswerIsAFailure() async throws {
    let server = try Server()
    server.answers([.finish])
    #expect(await server.download() == .failure(.failed(0)))
    #expect(!server.hasFile)
}

@Test func aConnectionThatIsLostOnTheWayIsOffline() async throws {
    let server = try Server()
    server.answers([.respond(200), .data(Data("a".utf8)), .fail(URLError(.networkConnectionLost))])
    #expect(await server.download() == .failure(.offline))
}

@Test func anAddressThatIsNotAllowedIsNeverAsked() async throws {
    let server = try Server()
    server.answers([.respond(200), .finish])
    let other = try #require(URL(string: server.path("a", host: "example.invalid")))
    #expect(await server.download(other) == .failure(.refusedAddress))
    #expect(server.asked == [])
    #expect(!server.hasFile)
}

@Test func theSessionHasItsTimeLimitsAndKeepsNothing() async throws {
    let server = try Server()
    server.answers([.respond(200), .finish])
    struct Seen: Equatable {
        var request: TimeInterval
        var resource: TimeInterval
        var cacheOnDisk: Int
        var sharesCookies: Bool
    }
    let seen = OSAllocatedUnfairLock<Seen?>(initialState: nil)
    let downloader = WebDownloader(configure: { configuration in
        let now = Seen(request: configuration.timeoutIntervalForRequest,
                       resource: configuration.timeoutIntervalForResource,
                       cacheOnDisk: configuration.urlCache?.diskCapacity ?? 0,
                       sharesCookies: configuration.httpCookieStorage === HTTPCookieStorage.shared)
        seen.withLock { $0 = now }
        configuration.protocolClasses = [StubProtocol.self]
    })
    _ = try await downloader.download(server.address, to: server.file)
    #expect(seen.withLock { $0 } == Seen(request: 30, resource: 300, cacheOnDisk: 0, sharesCookies: false))
}
