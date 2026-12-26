import Foundation
import UIKit

final class AppUpdater {
    static let shared = AppUpdater()

    private let releaseAPIURL = URL(string: "https://api.github.com/repos/xiagaogaozi/nailong-ark-remote-ios/releases/latest")!
    private let releasePageURL = URL(string: "https://github.com/xiagaogaozi/nailong-ark-remote-ios/releases/latest")!

    var onStateChanged: (([String: Any]) -> Void)?

    private var state: [String: Any]
    private var latestReleasePageURL: URL?

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.3.7"
    }

    private init() {
        let ver = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.3.7"
        self.state = [
            "phase": "idle",
            "currentVersion": ver
        ]
    }

    func getStateJsonString() -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: state),
              let json = String(data: data, encoding: .utf8) else {
            return "{\"phase\":\"idle\",\"currentVersion\":\"\(currentVersion)\"}"
        }
        return json
    }

    func getStateDictionary() -> [String: Any] {
        state
    }

    func checkForUpdate(silent: Bool) {
        updateState([
            "phase": "checking",
            "currentVersion": currentVersion
        ])

        var req = URLRequest(url: releaseAPIURL)
        req.timeoutInterval = 12
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("NailongArk-iOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                if silent {
                    self.updateState(["phase": "idle", "currentVersion": self.currentVersion])
                } else {
                    self.updateState([
                        "phase": "error",
                        "currentVersion": self.currentVersion,
                        "error": "检查更新失败：\(error.localizedDescription)"
                    ])
                }
                return
            }

            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String else {
                self.updateState([
                    "phase": silent ? "idle" : "up_to_date",
                    "currentVersion": self.currentVersion
                ])
                return
            }

            let latest = tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            if let htmlUrlStr = json["html_url"] as? String, let htmlUrl = URL(string: htmlUrlStr) {
                self.latestReleasePageURL = htmlUrl
            }

            if self.isNewer(remote: latest, local: self.currentVersion) {
                self.updateState([
                    "phase": "available",
                    "currentVersion": self.currentVersion,
                    "latestVersion": latest
                ])
            } else {
                self.updateState([
                    "phase": "up_to_date",
                    "currentVersion": self.currentVersion,
                    "latestVersion": latest
                ])
            }
        }.resume()
    }

    func openUpdatePage() {
        let target = latestReleasePageURL ?? releasePageURL
        DispatchQueue.main.async {
            UIApplication.shared.open(target, options: [:], completionHandler: nil)
        }
    }

    private func updateState(_ next: [String: Any]) {
        DispatchQueue.main.async {
            self.state = next
            self.onStateChanged?(next)
        }
    }

    private func isNewer(remote: String, local: String) -> Bool {
        let r = remote.split(separator: ".").map { Int($0) ?? 0 }
        let l = local.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(r.count, l.count)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}
