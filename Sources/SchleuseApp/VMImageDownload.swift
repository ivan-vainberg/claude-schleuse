import Foundation
import SchleuseVMCore
import Darwin

/// Streams the public Apple restore image directly to the selected storage.
/// No cookies, credentials, API keys or internal-volume download staging.
final class VMImageDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let source: URL
    private let destination: URL
    private let temporary: URL
    private let file: FileHandle
    private let progress: @Sendable (Double?) -> Void
    private let completion: @Sendable (Result<URL, Error>) -> Void
    private var session: URLSession?
    private var task: URLSessionDataTask?
    // The following state is accessed only on the serial delegate queue.
    private var expected: Int64 = 0
    private var received: Int64 = 0
    private var failed: Error?
    init(source: URL, destination: URL, progress: @escaping @Sendable (Double?) -> Void,
         completion: @escaping @Sendable (Result<URL, Error>) -> Void) throws {
        guard Self.allowed(source), !FileManager.default.fileExists(atPath: destination.path) else { throw VMStorageError.invalidWorkspace }
        self.source = source; self.destination = destination
        self.temporary = destination.deletingLastPathComponent().appendingPathComponent(".download-" + UUID().uuidString)
        self.progress = progress; self.completion = completion
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw VMStorageError.invalidWorkspace }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        super.init()
    }
    static func allowed(_ url: URL) -> Bool {
        VMRestoreSource.allows(url)
    }
    func start() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.urlCache = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 45; config.timeoutIntervalForResource = 86_400
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        self.session = session; let task = session.dataTask(with: source); self.task = task; task.resume()
    }
    func cancel() { task?.cancel() }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(Self.allowed) == true ? request : nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.url.map(Self.allowed) == true else {
            failed = URLError(.badServerResponse); completionHandler(.cancel); return
        }
        expected = response.expectedContentLength; completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failed == nil else { return }
        do {
            try file.write(contentsOf: data); received += Int64(data.count)
            progress(expected > 0 ? min(1, Double(received) / Double(expected)) : nil)
        } catch { failed = error; dataTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate(); self.session = nil; self.task = nil }
        do {
            try file.synchronize(); try file.close()
            if let error = failed ?? error { throw error }
            guard received > 0, expected <= 0 || received == expected,
                  !FileManager.default.fileExists(atPath: destination.path) else { throw URLError(.badServerResponse) }
            try FileManager.default.moveItem(at: temporary, to: destination)
            completion(.success(destination))
        } catch { try? file.close(); completion(.failure(error)) }
    }
}
