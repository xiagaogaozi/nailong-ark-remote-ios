import Foundation
import UIKit
import UserNotifications

final class NotificationHelper: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationHelper()

    var notificationsEnabled: Bool = true
    var activeHostLabel: String = ""
    var onConversationTapped: ((String) -> Void)?

    private let lock = NSLock()
    private var recentDedupe: [String: Date] = [:]

    private override init() {
        super.init()
    }

    func configure() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestPermission(completion: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                completion(granted)
            }
        }
    }

    func showAlert(title: String, body: String, conversationId: String? = nil, dedupeKey: String? = nil) {
        guard notificationsEnabled else { return }

        if let key = dedupeKey, !key.isEmpty {
            lock.lock()
            let now = Date()
            if let last = recentDedupe[key], now.timeIntervalSince(last) < 3.0 {
                lock.unlock()
                return
            }
            recentDedupe[key] = now
            if recentDedupe.count > 64 {
                recentDedupe = recentDedupe.filter { now.timeIntervalSince($0.value) < 30.0 }
            }
            lock.unlock()
        }

        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? "奶龙方舟" : title
        content.body = body.isEmpty ? "电脑端会话有新动态，点按查看" : body
        content.sound = .default
        if let conversationId = conversationId, !conversationId.isEmpty {
            content.userInfo = ["conversationId": conversationId]
        }

        let request = UNNotificationRequest(
            identifier: "ark-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func inspectServerFrameForBackgroundAlert(_ text: String, isForeground: Bool) {
        guard !isForeground, notificationsEnabled else { return }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = obj["event"] as? String else {
            return
        }

        let payload = obj["data"] as? [String: Any] ?? [:]
        let conversationId = (payload["conversationId"] as? String) ?? (payload["id"] as? String) ?? ""

        switch event {
        case "awaiting_approval", "approval_required", "tool_approval":
            let toolName = (payload["toolName"] as? String) ?? (payload["tool"] as? String) ?? "操作"
            showAlert(
                title: "奶龙方舟 · 等待授权",
                body: "电脑端请求确认操作：\(toolName)",
                conversationId: conversationId,
                dedupeKey: "approval:\(conversationId):\(toolName)"
            )
        case "turn_completed", "session_completed", "conversation_done", "reply_completed":
            showAlert(
                title: activeHostLabel.isEmpty ? "奶龙方舟" : "奶龙方舟 · \(activeHostLabel)",
                body: "电脑端会话已完成或等待你的进一步指示，点按查看",
                conversationId: conversationId,
                dedupeKey: "done:\(conversationId)"
            )
        case "error", "session_error":
            let errMsg = (payload["errorMessage"] as? String) ?? (payload["message"] as? String) ?? "会话已停止，点按查看详情"
            showAlert(
                title: "奶龙方舟 · 任务已停止",
                body: errMsg,
                conversationId: conversationId,
                dedupeKey: "err:\(conversationId)"
            )
        default:
            break
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if UIApplication.shared.applicationState == .active {
            completionHandler([])
        } else {
            completionHandler([.banner, .sound])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let cid = response.notification.request.content.userInfo["conversationId"] as? String, !cid.isEmpty {
            DispatchQueue.main.async {
                self.onConversationTapped?(cid)
            }
        }
        completionHandler()
    }
}
