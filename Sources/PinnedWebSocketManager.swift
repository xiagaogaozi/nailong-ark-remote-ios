import Foundation
import UIKit

final class PinnedWebSocketManager {
    struct SocketEvent {
        let id: String
        let type: String
        let text: String?
    }

    var onEvent: ((SocketEvent) -> Void)?
    var isAppForeground: () -> Bool = { true }

    private let lock = NSLock()
    private var sessions: [String: SocketConnection] = [:]

    func connect(id: String, url: URL, pin: String) {
        close(id: id, silent: true)

        let conn = SocketConnection(
            id: id,
            url: url,
            pin: pin,
            isAppForeground: isAppForeground,
            onEvent: { [weak self] event in
                self?.handleConnectionEvent(event)
            }
        )

        lock.lock()
        sessions[id] = conn
        lock.unlock()

        conn.start()
    }

    func send(id: String, text: String) -> Bool {
        lock.lock()
        let conn = sessions[id]
        lock.unlock()
        guard let conn = conn else { return false }
        conn.send(text: text)
        return true
    }

    func close(id: String, silent: Bool = false) {
        lock.lock()
        let conn = sessions.removeValue(forKey: id)
        lock.unlock()
        conn?.close(silent: silent)
    }

    func disconnectAll() {
        lock.lock()
        let all = Array(sessions.values)
        sessions.removeAll()
        lock.unlock()
        for conn in all {
            conn.close(silent: true)
        }
    }

    private func handleConnectionEvent(_ event: SocketEvent) {
        if event.type == "close" || event.type == "error" {
            lock.lock()
            sessions.removeValue(forKey: event.id)
            lock.unlock()
        }
        DispatchQueue.main.async {
            self.onEvent?(event)
        }
    }
}

private final class SocketConnection: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate {
    private let id: String
    private let url: URL
    private let pin: String
    private let isAppForeground: () -> Bool
    private let onEvent: (PinnedWebSocketManager.SocketEvent) -> Void

    private let stateLock = NSLock()
    private var closed = false
    private var pinRejected = false
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var pingTimer: DispatchSourceTimer?

    init(
        id: String,
        url: URL,
        pin: String,
        isAppForeground: @escaping () -> Bool,
        onEvent: @escaping (PinnedWebSocketManager.SocketEvent) -> Void
    ) {
        self.id = id
        self.url = url
        self.pin = pin
        self.isAppForeground = isAppForeground
        self.onEvent = onEvent
        super.init()
    }

    func start() {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 300

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: queue)

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("NailongArk-iOS/1.4.8", forHTTPHeaderField: "User-Agent")

        let wsTask = urlSession.webSocketTask(with: request)
        wsTask.maximumMessageSize = 8 * 1024 * 1024

        stateLock.lock()
        if closed {
            stateLock.unlock()
            urlSession.invalidateAndCancel()
            return
        }
        self.session = urlSession
        self.task = wsTask
        stateLock.unlock()

        wsTask.resume()
        receiveNext()
    }

    func send(text: String) {
        stateLock.lock()
        let activeTask = closed ? nil : task
        stateLock.unlock()
        guard let wsTask = activeTask else { return }

        wsTask.send(.string(text)) { [weak self] error in
            if let error = error {
                self?.finishWithFailure(reason: error.localizedDescription)
            }
        }
    }

    func close(silent: Bool) {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let currentTask = task
        let currentSession = session
        let timer = pingTimer
        task = nil
        session = nil
        pingTimer = nil
        stateLock.unlock()

        timer?.cancel()
        currentTask?.cancel(with: .normalClosure, reason: nil)
        currentSession?.invalidateAndCancel()

        if !silent {
            onEvent(.init(id: id, type: "close", text: "CLOSED"))
        }
    }

    private func startPingTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 25, repeating: 25)
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            let activeTask = self.closed ? nil : self.task
            self.stateLock.unlock()
            activeTask?.sendPing { error in
                if let error = error {
                    self.finishWithFailure(reason: error.localizedDescription)
                }
            }
        }
        stateLock.lock()
        if !closed {
            self.pingTimer = timer
            stateLock.unlock()
            timer.resume()
        } else {
            stateLock.unlock()
        }
    }

    private func receiveNext() {
        stateLock.lock()
        let activeTask = closed ? nil : task
        stateLock.unlock()
        guard let wsTask = activeTask else { return }

        wsTask.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    NotificationHelper.shared.inspectServerFrameForBackgroundAlert(
                        text,
                        isForeground: self.isAppForeground()
                    )
                    self.onEvent(.init(id: self.id, type: "message", text: text))
                case .data(let data):
                    let maxBinaryBytes = 4 * 1024 * 1024 + 76
                    if data.count > maxBinaryBytes {
                        self.finishWithFailure(reason: "INVALID")
                        return
                    }
                    let b64 = data.base64EncodedString()
                    self.onEvent(.init(id: self.id, type: "binary", text: b64))
                @unknown default:
                    break
                }
                self.receiveNext()
            case .failure(let error):
                self.finishWithFailure(reason: self.mapErrorReason(error))
            }
        }
    }

    private func mapErrorReason(_ error: Error) -> String {
        stateLock.lock()
        let wasPinRejected = pinRejected
        stateLock.unlock()

        if wasPinRejected {
            return "TLS certificate pin mismatch"
        }

        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain {
            switch nsErr.code {
            case NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired,
                 NSURLErrorSecureConnectionFailed:
                return "TLS certificate verification failed"
            case NSURLErrorCancelled:
                return wasPinRejected ? "TLS certificate pin mismatch" : "CLOSED"
            default:
                break
            }
        }
        return error.localizedDescription.isEmpty ? "NETWORK" : error.localizedDescription
    }

    private func finishWithFailure(reason: String) {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let currentTask = task
        let currentSession = session
        let timer = pingTimer
        task = nil
        session = nil
        pingTimer = nil
        stateLock.unlock()

        timer?.cancel()
        currentTask?.cancel(with: .goingAway, reason: nil)
        currentSession?.invalidateAndCancel()
        onEvent(.init(id: id, type: "close", text: reason))
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        startPingTimer()
        onEvent(.init(id: id, type: "open", text: nil))
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 } ?? "CLOSED"
        finishWithFailure(reason: reasonText)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            finishWithFailure(reason: mapErrorReason(error))
        } else {
            finishWithFailure(reason: "CLOSED")
        }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleAuthChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleAuthChallenge(challenge, completionHandler: completionHandler)
    }

    private func handleAuthChallenge(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let (disposition, credential) = CertificatePinning.evaluate(
            challenge: challenge,
            expectedPin: pin,
            expectedHost: url.host
        )
        if disposition == .cancelAuthenticationChallenge && !pin.isEmpty {
            stateLock.lock()
            pinRejected = true
            stateLock.unlock()
        }
        completionHandler(disposition, credential)
    }
}
