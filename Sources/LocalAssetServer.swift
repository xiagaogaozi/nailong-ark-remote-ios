import Foundation
import Network

final class LocalAssetServer {
    private let preferredPort: UInt16 = 48271
    private let queue = DispatchQueue(label: "com.nailong.ark.remote.localserver", qos: .userInitiated)
    private let rootDirectory: URL
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var isRunning = false

    var baseURL: URL? {
        guard port > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/")
    }

    init() {
        if let bundleAssets = Bundle.main.url(forResource: "WebAssets", withExtension: nil) {
            self.rootDirectory = bundleAssets.standardizedFileURL
        } else {
            self.rootDirectory = Bundle.main.bundleURL.standardizedFileURL
        }
    }

    func start(completion: @escaping (URL?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.isRunning, let url = self.baseURL {
                DispatchQueue.main.async { completion(url) }
                return
            }
            self.startListener(port: NWEndpoint.Port(rawValue: self.preferredPort), allowFallback: true, completion: completion)
        }
    }

    func ensureRunning(completion: @escaping (URL?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.isRunning, self.listener != nil, let url = self.baseURL {
                DispatchQueue.main.async { completion(url) }
                return
            }
            self.stopInternal()
            self.startListener(port: NWEndpoint.Port(rawValue: self.preferredPort), allowFallback: true, completion: completion)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopInternal()
        }
    }

    private func stopInternal() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    private func startListener(
        port requestedPort: NWEndpoint.Port?,
        allowFallback: Bool,
        completion: @escaping (URL?) -> Void
    ) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let requestedPort = requestedPort {
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: requestedPort)
        } else {
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        }

        do {
            let newListener = try NWListener(using: params)
            var didComplete = false
            let finish: (URL?) -> Void = { url in
                guard !didComplete else { return }
                didComplete = true
                DispatchQueue.main.async { completion(url) }
            }

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    if let assigned = newListener.port?.rawValue, assigned > 0 {
                        self.port = assigned
                        self.isRunning = true
                        finish(self.baseURL)
                    } else {
                        finish(nil)
                    }
                case .failed:
                    self.isRunning = false
                    newListener.cancel()
                    if allowFallback && requestedPort != nil {
                        self.startListener(port: nil, allowFallback: false, completion: { url in
                            finish(url)
                        })
                    } else {
                        finish(nil)
                    }
                case .cancelled:
                    self.isRunning = false
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            self.listener = newListener
            newListener.start(queue: queue)
        } catch {
            if allowFallback && requestedPort != nil {
                startListener(port: nil, allowFallback: false, completion: completion)
            } else {
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data = data, !data.isEmpty {
                accumulated.append(data)
            }

            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = accumulated.subdata(in: 0..<headerEnd.lowerBound)
                self.respond(to: headerData, on: connection)
            } else if isComplete || accumulated.count > 65536 {
                self.sendResponse(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8), on: connection)
            } else {
                self.receiveRequest(on: connection, buffer: accumulated)
            }
        }
    }

    private func respond(to headerData: Data, on connection: NWConnection) {
        guard let requestText = String(data: headerData, encoding: .utf8),
              let firstLine = requestText.components(separatedBy: "\r\n").first else {
            sendResponse(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8), on: connection)
            return
        }

        let parts = firstLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else {
            sendResponse(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8), on: connection)
            return
        }

        let method = String(parts[0]).uppercased()
        guard method == "GET" || method == "HEAD" else {
            sendResponse(status: "405 Method Not Allowed", contentType: "text/plain; charset=utf-8", body: Data("Method Not Allowed".utf8), on: connection)
            return
        }

        let rawTarget = String(parts[1])
        let pathOnly = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        let decodedPath = pathOnly.removingPercentEncoding ?? pathOnly
        let relativePath = (decodedPath == "/" || decodedPath.isEmpty) ? "index.html" : String(decodedPath.dropFirst())

        let candidateURL = rootDirectory.appendingPathComponent(relativePath).standardizedFileURL
        let rootPrefix = rootDirectory.path.hasSuffix("/") ? rootDirectory.path : (rootDirectory.path + "/")

        guard candidateURL.path.hasPrefix(rootPrefix),
              FileManager.default.fileExists(atPath: candidateURL.path),
              let fileData = try? Data(contentsOf: candidateURL) else {
            sendResponse(status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8), on: connection)
            return
        }

        let mime = mimeType(for: candidateURL.pathExtension.lowercased())
        sendResponse(
            status: "200 OK",
            contentType: mime,
            body: method == "HEAD" ? Data() : fileData,
            explicitLength: fileData.count,
            on: connection
        )
    }

    private func sendResponse(
        status: String,
        contentType: String,
        body: Data,
        explicitLength: Int? = nil,
        on connection: NWConnection
    ) {
        let length = explicitLength ?? body.count
        let header =
            "HTTP/1.1 \(status)\r\n" +
            "Content-Type: \(contentType)\r\n" +
            "Content-Length: \(length)\r\n" +
            "Cache-Control: no-store\r\n" +
            "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "woff2": return "font/woff2"
        case "ico": return "image/x-icon"
        default: return "application/octet-stream"
        }
    }
}
