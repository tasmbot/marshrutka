#if os(macOS) && PUBLIC_ZIP
import Foundation
import Observation

/// Keep credentials in memory, never send a local ticket through a proxy or redirect.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum DesktopHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
}

struct LocalTicket: Decodable {
    let port: Int
    private let token: String
    var valid: Bool { (1024...65535).contains(port) && token.count == 43 }
    var address: String { "http://127.0.0.1:\(port)" }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    func get<T: Decodable>(_ path: String, term: String? = nil, board: Board? = nil) async throws -> T {
        guard valid, var c = URLComponents(string: address + "/" + path) else { throw APIError.address }
        if let term { c.queryItems = [URLQueryItem(name: "q", value: term)] }
        guard let url = c.url else { throw APIError.address }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let board {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.dateEncodingStrategy = .iso8601
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(Payload(platforms: board.platforms, limit: board.limit))
        }
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.invalidResponse }
        return try APIClient.decode(T.self, data)
    }

    private struct Payload: Encodable {
        let platforms: [Boarding]
        let limit: Int
    }
}

@MainActor @Observable
final class LocalServer {
    static let shared = LocalServer()
    private(set) var status = "Остановлен"
    private(set) var starting = false
    private(set) var ticket: LocalTicket?
    @ObservationIgnored private var child: Process?
    @ObservationIgnored private var control: FileHandle?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    private let helper: URL

    init(helper: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/MarshrutkaAPI")) {
        self.helper = helper
    }

    func apply(_ prefs: Preferences) {
        if prefs.runLocalServer == true && prefs.server.isEmpty { start() }
        else { stop() }
    }

    func stop(_ message: String = "Остановлен") {
        timeout?.cancel()
        timeout = nil
        ticket = nil
        starting = false
        status = message
        // Only this instance owns the write end. App crash also closes it.
        try? control?.close()
        control = nil
        child = nil
    }

    func start() {
        guard child == nil else { return }
        let task = Process()
        let input = Pipe(), output = Pipe()
        task.executableURL = helper
        task.currentDirectoryURL = FileManager.default.temporaryDirectory
        task.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8"]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        let failure = "Недоступен · работает автономный режим"
        task.terminationHandler = { [weak self] finished in
            Task { @MainActor in
                guard let self, self.child === finished else { return }
                self.stop(failure)
            }
        }
        do {
            try task.run()
            child = task
            control = input.fileHandleForWriting
            try control?.write(contentsOf: Data("Marshrutka/1\n".utf8))
        } catch { stop(failure); return }
        status = "Запускается…"
        starting = true
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            if self?.child === task { self?.stop(failure) }
        }
        let pipe = output.fileHandleForReading
        Task { [weak self] in
            let data = await Task.detached { pipe.availableData }.value
            guard let self, self.child === task else { return }
            guard let result = try? JSONDecoder().decode(LocalTicket.self, from: data),
                  result.valid, task.isRunning else { self.stop(failure); return }
            do {
                let ready: Health = try await result.get("ready")
                guard self.child === task else { return }
                guard ready.status == "ready" else { self.stop(failure); return }
                self.status = "Работает · 127.0.0.1:\(result.port)"
                self.ticket = result
                self.starting = false
                self.timeout?.cancel()
            } catch { if self.child === task { self.stop(failure) } }
        }
    }
}
#endif
