import Foundation
import os

/// Why a download gave nothing. Never holds a path.
enum DownloadFailure: Error, Equatable, Sendable {
    case offline, timedOut
    case refusedAddress // not https to Microsoft's download host, at the start or after a redirect
    case status(Int)
    case tooLarge, notWritable
    case failed(Int) // the code of the system's error
}

/// Where a finished download came from.
struct Downloaded: Equatable, Sendable {
    var url: URL // after every redirect
    var status: Int
}

protocol Downloading: Sendable {
    /// Writes what is at `url` to `file`, which is not there yet.
    func download(_ url: URL, to file: URL) async throws(DownloadFailure) -> Downloaded
}

enum DownloadRules {
    static let host = "download.microsoft.com"

    /// Https to the host exactly, without a user, a password or a port. Asked for the first request, for every
    /// redirect and for the address that answered.
    static func allows(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host(percentEncoded: true)?.lowercased() == host
            && url.user(percentEncoded: true) == nil && url.password(percentEncoded: true) == nil && url.port == nil
    }

    /// `bytes` is below 0 if the server does not say.
    static func isTooLarge(_ bytes: Int64) -> Bool { bytes > Int64(AptosPackage.maximumBytes) }
}

/// The download over the network. Its tests answer every request themselves, so that none reaches the network.
struct WebDownloader: Downloading {
    /// A test puts a `URLProtocol` of its own here, so that nothing goes to the network.
    var configure: (@Sendable (URLSessionConfiguration) -> Void)? = nil

    func download(_ url: URL, to file: URL) async throws(DownloadFailure) -> Downloaded {
        guard DownloadRules.allows(url) else { throw .refusedAddress }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        configure?(configuration)
        let receiver = Receiver(file)
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let result = await withCheckedContinuation { done in
            receiver.start(session.dataTask(with: url), done)
        }
        return try result.get()
    }
}

/// Writes one answer to the file and stops the task at the first thing that is wrong.
private final class Receiver: NSObject, URLSessionDataDelegate, Sendable {
    private typealias Done = CheckedContinuation<Result<Downloaded, DownloadFailure>, Never>

    private struct State {
        var done: Done?
        var failure: DownloadFailure? // the first
        var answer: Downloaded?
        var descriptor: Int32 = -1
        var count: Int64 = 0
    }

    private let file: URL
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ file: URL) { self.file = file }

    func start(_ task: URLSessionDataTask, _ done: CheckedContinuation<Result<Downloaded, DownloadFailure>, Never>) {
        state.withLock { $0.done = done }
        task.resume()
    }

    private func fail(_ failure: DownloadFailure) {
        state.withLock { $0.failure = $0.failure ?? failure }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        if let url = request.url, DownloadRules.allows(url) {
            completionHandler(request)
        } else {
            fail(.refusedAddress)
            completionHandler(nil)
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let answer = response as? HTTPURLResponse, let url = answer.url, DownloadRules.allows(url) else {
            fail(.refusedAddress)
            return completionHandler(.cancel)
        }
        guard answer.statusCode == 200 else {
            fail(.status(answer.statusCode))
            return completionHandler(.cancel)
        }
        guard !DownloadRules.isTooLarge(response.expectedContentLength) else {
            fail(.tooLarge)
            return completionHandler(.cancel)
        }
        let descriptor = file.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600) } ?? -1
        }
        guard descriptor >= 0 else {
            fail(.notWritable)
            return completionHandler(.cancel)
        }
        state.withLock {
            $0.descriptor = descriptor
            $0.answer = Downloaded(url: url, status: answer.statusCode)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let isGoingOn = state.withLock { state in
            guard state.failure == nil, state.descriptor >= 0 else { return false }
            state.count += Int64(data.count)
            if DownloadRules.isTooLarge(state.count) {
                state.failure = .tooLarge
            } else if !writeAll(data, to: state.descriptor) {
                state.failure = .notWritable
            }
            return state.failure == nil
        }
        if !isGoingOn { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (done, result) = state.withLock { state -> (Done?, Result<Downloaded, DownloadFailure>) in
            if state.descriptor >= 0, close(state.descriptor) != 0 { state.failure = state.failure ?? .notWritable }
            state.descriptor = -1
            let done = state.done
            state.done = nil
            if let failure = state.failure { return (done, .failure(failure)) }
            if let error { return (done, .failure(Self.failure(error))) }
            guard let answer = state.answer else { return (done, .failure(.failed(0))) }
            return (done, .success(answer))
        }
        done?.resume(returning: result)
    }

    private static func failure(_ error: any Error) -> DownloadFailure {
        guard let error = error as? URLError else { return .failed((error as NSError).code) }
        return switch error.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost,
             .dataNotAllowed, .internationalRoamingOff: .offline
        case .timedOut: .timedOut
        default: .failed(error.errorCode)
        }
    }
}
