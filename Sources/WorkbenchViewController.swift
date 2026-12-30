import Foundation
import UIKit
import WebKit

private final class ReaderMenuWebView: WKWebView {
    var onReaderSelectionAction: ((String) -> Void)?
    var suppressFormAccessoryBar: Bool = false {
        didSet {
            guard suppressFormAccessoryBar != oldValue else { return }
            Self.activeFirstResponder(in: self)?.reloadInputViews()
        }
    }
    var readerSelectionActive: Bool = false {
        didSet {
            guard readerSelectionActive != oldValue else { return }
            if #available(iOS 16.0, *) {
                UIMenuSystem.context.setNeedsRebuild()
            } else {
                UIMenuController.shared.menuItems = readerSelectionActive ? [
                    UIMenuItem(title: "修改", action: #selector(handleReaderEditMenuAction(_:))),
                    UIMenuItem(title: "删除", action: #selector(handleReaderDeleteMenuAction(_:)))
                ] : nil
                UIMenuController.shared.update()
            }
        }
    }

    override var inputAccessoryView: UIView? {
        if suppressFormAccessoryBar {
            return nil
        }
        return super.inputAccessoryView
    }

    private static func activeFirstResponder(in view: UIView) -> UIResponder? {
        if view.isFirstResponder { return view }
        for subview in view.subviews {
            if let responder = activeFirstResponder(in: subview) {
                return responder
            }
        }
        return nil
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard #available(iOS 16.0, *), builder.system == .context, readerSelectionActive else { return }
        let editCmd = UICommand(title: "修改", action: #selector(handleReaderEditMenuAction(_:)))
        let deleteCmd = UICommand(title: "删除", action: #selector(handleReaderDeleteMenuAction(_:)))
        let menu = UIMenu(title: "", options: .displayInline, children: [editCmd, deleteCmd])
        builder.insertChild(menu, atStartOfMenu: builder.menu(for: .standardEdit) == nil ? .root : .standardEdit)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(handleReaderEditMenuAction(_:)) || action == #selector(handleReaderDeleteMenuAction(_:)) {
            return readerSelectionActive
        }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func handleReaderEditMenuAction(_ sender: Any?) {
        onReaderSelectionAction?("edit")
    }

    @objc private func handleReaderDeleteMenuAction(_ sender: Any?) {
        onReaderSelectionAction?("delete")
    }
}

final class WorkbenchViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let localServer = LocalAssetServer()
    private let socketManager = PinnedWebSocketManager()

    private var webView: ReaderMenuWebView!
    private var userContentController: WKUserContentController!
    private var messageAreaDismissTap: UITapGestureRecognizer?

    private var isLightBars = false
    private var isForeground = true
    private var currentImeBottom: CGFloat = 0
    private var lastPushedSafeAreaKey: String = ""

    private var trustedHost: String = ""
    private var trustedPin: String = ""
    private var connectedHostName: String = ""
    private var inRemoteWorkbench = false {
        didSet {
            webView?.suppressFormAccessoryBar = false
        }
    }

    private var isIPhoneRemoteWorkbench: Bool {
        inRemoteWorkbench && UIDevice.current.userInterfaceIdiom == .phone
    }

    private var eventListeners: [String: Set<String>] = [:]
    private var pendingConversationTapId: String?

    private var effectiveTopInset: CGFloat {
        let top = view.safeAreaInsets.top
        if top > 0 { return top }
        return view.window?.windowScene?.statusBarManager?.statusBarFrame.height ?? 0
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        isLightBars ? .darkContent : .lightContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        applyThemeBackground()
        setupWebView()
        setupBindings()
        observeKeyboard()
        startLocalServerAndLoadPicker(query: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        socketManager.disconnectAll()
        localServer.stop()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        pushSafeAreaToWebViewIfChanged()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        installBridgeUserScripts()
        pushSafeAreaToWebView(force: true)
    }

    func handleEnterForeground() {
        isForeground = true
        localServer.ensureRunning { [weak self] url in
            guard let self = self else { return }
            if !self.inRemoteWorkbench, self.webView.url == nil, let url = url {
                self.webView.load(URLRequest(url: url))
            }
        }
        pushSafeAreaToWebView(force: true)
    }

    func handleEnterBackground() {
        isForeground = false
    }

    // MARK: - Setup

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let controller = WKUserContentController()
        controller.add(WeakScriptMessageHandler(delegate: self), name: "bridge")
        controller.add(WeakScriptMessageHandler(delegate: self), name: "mobileHost")
        self.userContentController = controller
        config.userContentController = controller

        installBridgeUserScripts()

        let wv = ReaderMenuWebView(frame: .zero, configuration: config)
        wv.suppressFormAccessoryBar = false
        wv.onReaderSelectionAction = { [weak self] action in
            self?.webView?.evaluateJavaScript("window.__novelStudioNativeSelectionAction && window.__novelStudioNativeSelectionAction('\(action)')", completionHandler: nil)
        }
        wv.translatesAutoresizingMaskIntoConstraints = false
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.bounces = false
        wv.scrollView.minimumZoomScale = 1.0
        wv.scrollView.maximumZoomScale = 1.0
        wv.scrollView.delegate = self
        wv.scrollView.pinchGestureRecognizer?.isEnabled = false
        wv.allowsBackForwardNavigationGestures = false
        if #available(iOS 16.4, *) {
            wv.isInspectable = false
        }

        // Edge-to-edge full screen: no dedicated top bar container behind the status bar.
        view.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: view.topAnchor),
            wv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            wv.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(handleMessageAreaDismissTap(_:)))
        dismissTap.cancelsTouchesInView = false
        dismissTap.delaysTouchesBegan = false
        dismissTap.delaysTouchesEnded = false
        dismissTap.delegate = self
        wv.addGestureRecognizer(dismissTap)
        self.messageAreaDismissTap = dismissTap
        self.webView = wv
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === messageAreaDismissTap {
            return isIPhoneRemoteWorkbench && (webView?.suppressFormAccessoryBar ?? false)
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === messageAreaDismissTap
    }

    @objc private func handleMessageAreaDismissTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              isIPhoneRemoteWorkbench,
              webView?.suppressFormAccessoryBar == true,
              let wv = webView else {
            return
        }
        let point = recognizer.location(in: wv)
        guard point.x.isFinite, point.y.isFinite else { return }
        let js = "window.__nlIOSDismissChatComposerAt && window.__nlIOSDismissChatComposerAt(\(point.x), \(point.y));"
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { nil }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if scrollView.zoomScale != 1.0 {
            scrollView.setZoomScale(1.0, animated: false)
        }
    }

    private func setupBindings() {
        socketManager.isAppForeground = { [weak self] in
            self?.isForeground ?? true
        }

        socketManager.onEvent = { [weak self] event in
            guard let self = self else { return }
            var payload: [String: Any] = [
                "id": event.id,
                "type": event.type
            ]
            if let text = event.text {
                payload["text"] = text
            }
            self.emitPluginEvent(eventName: "socket", data: payload)
        }

        NotificationHelper.shared.onConversationTapped = { [weak self] conversationId in
            self?.dispatchNotificationTap(conversationId: conversationId)
        }

        AppUpdater.shared.onStateChanged = { [weak self] state in
            self?.pushUpdaterStateToWebView(state)
        }
    }

    private func observeKeyboard() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    @objc private func handleKeyboardFrame(_ note: Notification) {
        guard let info = note.userInfo,
              let endFrame = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else {
            return
        }
        let converted = view.convert(endFrame, from: nil)
        let overlap = max(0, view.bounds.maxY - converted.minY)
        let safeBottom = view.safeAreaInsets.bottom
        currentImeBottom = max(0, overlap - safeBottom)
        pushSafeAreaToWebView()
    }

    @objc private func handleKeyboardHide(_ note: Notification) {
        currentImeBottom = 0
        pushSafeAreaToWebView()
    }

    private func startLocalServerAndLoadPicker(query: String?) {
        localServer.start { [weak self] baseURL in
            guard let self = self, let baseURL = baseURL else { return }
            var targetURL = baseURL
            if let query = query, !query.isEmpty,
               var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) {
                comps.query = query
                if let built = comps.url {
                    targetURL = built
                }
            }
            self.webView.load(URLRequest(url: targetURL))
        }
    }

    // MARK: - Bridge Script Injection

    private func installBridgeUserScripts() {
        guard userContentController != nil else { return }
        userContentController.removeAllUserScripts()

        let hostNameJson = jsonStringLiteral(connectedHostName)
        let updateStateJson = AppUpdater.shared.getStateJsonString()
        let topCssValue = cssSafeInsetValue(effectiveTopInset, fallbackEnv: "safe-area-inset-top")
        let bottomCssValue = cssSafeInsetValue(view.safeAreaInsets.bottom, fallbackEnv: "safe-area-inset-bottom")
        let imeInset = String(format: "%.1fpx", currentImeBottom)
        let edgeSafeAreaCssJson = jsonStringLiteral(Self.edgeToEdgeSafeAreaCSS)

        let scriptSource = """
        (function() {
          window.__nailongHostName = \(hostNameJson);
          window.__nailongMobileUpdaterState = \(updateStateJson);
          var edgeCssText = \(edgeSafeAreaCssJson);

          var ensureEdgeStyle = function() {
            var parent = document.head || document.documentElement;
            if (!parent) return;
            var style = document.getElementById('nl-ios-edge-safe-area');
            if (!style) {
              style = document.createElement('style');
              style.id = 'nl-ios-edge-safe-area';
              style.textContent = edgeCssText;
              parent.appendChild(style);
            } else if (parent.lastElementChild !== style) {
              parent.appendChild(style);
            }
          };

          var safeStyle = function() {
            if (!document.documentElement) return;
            var r = document.documentElement.style;
            r.setProperty('--nl-safe-top', '\(topCssValue)');
            r.setProperty('--nl-safe-bottom', '\(bottomCssValue)');
            r.setProperty('--nl-ime-bottom', '\(imeInset)');
            ensureEdgeStyle();
          };
          safeStyle();
          document.addEventListener('DOMContentLoaded', safeStyle);
          window.addEventListener('load', safeStyle);

          if (!window.Capacitor) {
            window.Capacitor = {};
          }

          var cap = window.Capacitor;
          var seq = 0;
          var callbacks = Object.create(null);

          cap.PluginHeaders = [
            {
              name: 'ArkRemote',
              methods: [
                { name: 'readHosts', rtype: 'promise' },
                { name: 'writeHosts', rtype: 'promise' },
                { name: 'scan', rtype: 'promise' },
                { name: 'setSystemBars', rtype: 'promise' },
                { name: 'openWorkbench', rtype: 'promise' },
                { name: 'requestNotificationPermission', rtype: 'promise' },
                { name: 'setNotificationsEnabled', rtype: 'promise' },
                { name: 'connect', rtype: 'promise' },
                { name: 'send', rtype: 'promise' },
                { name: 'close', rtype: 'promise' },
                { name: 'showNotification', rtype: 'promise' },
                { name: 'getUpdateState', rtype: 'promise' },
                { name: 'checkForUpdate', rtype: 'promise' },
                { name: 'downloadAndInstallUpdate', rtype: 'promise' },
                { name: 'removeListener', rtype: 'promise' },
                { name: 'addListener', rtype: 'callback' }
              ]
            }
          ];

          cap.nativePromise = function(pluginName, methodName, options) {
            return new Promise(function(resolve, reject) {
              var id = String(++seq);
              callbacks[id] = { resolve: resolve, reject: reject, keepAlive: false };
              window.webkit.messageHandlers.bridge.postMessage({
                callbackId: id,
                pluginId: pluginName,
                methodName: methodName,
                options: options || {}
              });
            });
          };

          cap.nativeCallback = function(pluginName, methodName, options, callback) {
            var id = String(++seq);
            callbacks[id] = { callback: callback, keepAlive: true };
            window.webkit.messageHandlers.bridge.postMessage({
              callbackId: id,
              pluginId: pluginName,
              methodName: methodName,
              options: options || {}
            });
            return id;
          };

          cap.fromNative = function(msg) {
            if (!msg || !msg.callbackId) return;
            var entry = callbacks[msg.callbackId];
            if (!entry) return;
            if (entry.keepAlive) {
              if (typeof entry.callback === 'function' && msg.data !== undefined) {
                try { entry.callback(msg.data); } catch (e) {}
              }
              if (msg.save === false) {
                delete callbacks[msg.callbackId];
              }
              return;
            }
            delete callbacks[msg.callbackId];
            if (msg.success) {
              entry.resolve(msg.data !== undefined ? msg.data : {});
            } else {
              var errMsg = (msg.error && msg.error.message) ? msg.error.message : 'FAILED';
              entry.reject(new Error(errMsg));
            }
          };

          window.nailongMobileHost = {
            isAndroidApp: function() { return true; },
            isIOSApp: function() { return true; },
            supportsNativeReaderMenu: true,
            setReaderSelectionActive: function(active) {
              window.webkit.messageHandlers.mobileHost.postMessage({ action: 'setReaderSelectionActive', active: !!active });
            },
            getHostName: function() { return window.__nailongHostName || ''; },
            getUpdateState: function() {
              try { return JSON.stringify(window.__nailongMobileUpdaterState || {}); }
              catch (e) { return '{}'; }
            },
            setSystemBars: function(light) {
              try { window.webkit.messageHandlers.mobileHost.postMessage({ action: 'setSystemBars', light: !!light }); } catch (e) {}
            },
            switchHost: function() {
              try { window.webkit.messageHandlers.mobileHost.postMessage({ action: 'switchHost' }); } catch (e) {}
            },
            disconnectAndPick: function() {
              try { window.webkit.messageHandlers.mobileHost.postMessage({ action: 'disconnectAndPick' }); } catch (e) {}
            },
            showNotification: function(title, body, conversationId) {
              try {
                window.webkit.messageHandlers.mobileHost.postMessage({
                  action: 'showNotification',
                  title: String(title || ''),
                  body: String(body || ''),
                  conversationId: String(conversationId || '')
                });
              } catch (e) {}
            },
            checkForUpdate: function(silent) {
              try { window.webkit.messageHandlers.mobileHost.postMessage({ action: 'checkForUpdate', silent: !!silent }); } catch (e) {}
            },
            downloadAndInstallUpdate: function() {
              try { window.webkit.messageHandlers.mobileHost.postMessage({ action: 'downloadAndInstallUpdate' }); } catch (e) {}
            }
          };
        })();
        """

        let userScript = WKUserScript(source: scriptSource, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        userContentController.addUserScript(userScript)
        if inRemoteWorkbench {
            userContentController.addUserScript(WKUserScript(source: Self.viewportLockScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            if isIPhoneRemoteWorkbench {
                userContentController.addUserScript(WKUserScript(source: Self.chatComposerBridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }

        if message.name == "mobileHost" {
            let action = body["action"] as? String
            if (action == "setReaderSelectionActive" || action == "setChatComposerActive"),
               !message.frameInfo.isMainFrame {
                return
            }
            handleMobileHostAction(body)
            return
        }

        if message.name == "bridge" {
            handleCapacitorCall(body)
        }
    }

    private func handleMobileHostAction(_ body: [String: Any]) {
        guard let action = body["action"] as? String else { return }
        switch action {
        case "setReaderSelectionActive" where inRemoteWorkbench:
            webView?.readerSelectionActive = (body["active"] as? Bool) ?? false
        case "setChatComposerActive" where isIPhoneRemoteWorkbench:
            webView?.suppressFormAccessoryBar = (body["active"] as? Bool) ?? false
        case "setSystemBars":
            let light = (body["light"] as? Bool) ?? false
            setSystemBars(light: light)
        case "switchHost":
            returnToHostPicker(disconnect: false)
        case "disconnectAndPick":
            returnToHostPicker(disconnect: true)
        case "showNotification":
            let title = (body["title"] as? String) ?? "奶龙方舟"
            let text = (body["body"] as? String) ?? ""
            let cid = (body["conversationId"] as? String) ?? ""
            NotificationHelper.shared.showAlert(title: title, body: text, conversationId: cid)
        case "checkForUpdate":
            let silent = (body["silent"] as? Bool) ?? false
            AppUpdater.shared.checkForUpdate(silent: silent)
        case "downloadAndInstallUpdate":
            AppUpdater.shared.openUpdatePage()
        default:
            break
        }
    }

    private func handleCapacitorCall(_ body: [String: Any]) {
        guard let callbackId = body["callbackId"] as? String,
              let methodName = body["methodName"] as? String else {
            return
        }
        let options = (body["options"] as? [String: Any]) ?? [:]

        switch methodName {
        case "readHosts":
            let json = HostVault.shared.read()
            if let json = json {
                resolveBridge(callbackId: callbackId, data: ["json": json])
            } else {
                resolveBridge(callbackId: callbackId, data: ["json": NSNull()])
            }

        case "writeHosts":
            guard let json = options["json"] as? String else {
                rejectBridge(callbackId: callbackId, message: "Missing json")
                return
            }
            do {
                try HostVault.shared.write(json)
                resolveBridge(callbackId: callbackId, data: [:])
            } catch {
                rejectBridge(callbackId: callbackId, message: "Could not persist hosts")
            }

        case "scan":
            presentQrScanner { [weak self] url in
                guard let self = self else { return }
                if let url = url, !url.isEmpty {
                    self.resolveBridge(callbackId: callbackId, data: ["url": url])
                } else {
                    self.rejectBridge(callbackId: callbackId, message: "CANCELLED")
                }
            }

        case "setSystemBars":
            let light = (options["light"] as? Bool) ?? false
            setSystemBars(light: light)
            resolveBridge(callbackId: callbackId, data: [:])

        case "openWorkbench":
            guard let urlString = options["url"] as? String,
                  let targetURL = URL(string: urlString),
                  let host = targetURL.host, !host.isEmpty else {
                rejectBridge(callbackId: callbackId, message: "INVALID")
                return
            }
            let pin = (options["pin"] as? String) ?? ""
            let hostName = (options["hostName"] as? String) ?? host
            openRemoteWorkbench(url: targetURL, pin: pin, hostName: hostName)
            resolveBridge(callbackId: callbackId, data: [:])

        case "requestNotificationPermission":
            NotificationHelper.shared.requestPermission { [weak self] granted in
                self?.resolveBridge(callbackId: callbackId, data: ["granted": granted])
            }

        case "setNotificationsEnabled":
            let enabled = (options["enabled"] as? Bool) ?? true
            let hostLabel = (options["hostLabel"] as? String) ?? ""
            NotificationHelper.shared.notificationsEnabled = enabled
            if !hostLabel.isEmpty {
                NotificationHelper.shared.activeHostLabel = hostLabel
            }
            resolveBridge(callbackId: callbackId, data: [:])

        case "connect":
            guard let id = options["id"] as? String, !id.isEmpty,
                  let urlStr = options["url"] as? String,
                  let url = URL(string: urlStr) else {
                rejectBridge(callbackId: callbackId, message: "INVALID")
                return
            }
            let pin = (options["pin"] as? String) ?? ""
            if !pin.isEmpty && !CertificatePinning.isValidPinFormat(pin.lowercased()) {
                rejectBridge(callbackId: callbackId, message: "PIN")
                return
            }
            socketManager.connect(id: id, url: url, pin: pin)
            resolveBridge(callbackId: callbackId, data: [:])

        case "send":
            guard let id = options["id"] as? String,
                  let text = options["text"] as? String else {
                rejectBridge(callbackId: callbackId, message: "INVALID")
                return
            }
            if socketManager.send(id: id, text: text) {
                resolveBridge(callbackId: callbackId, data: [:])
            } else {
                rejectBridge(callbackId: callbackId, message: "OFFLINE")
            }

        case "close":
            if let id = options["id"] as? String {
                socketManager.close(id: id, silent: true)
            }
            resolveBridge(callbackId: callbackId, data: [:])

        case "addListener":
            let eventName = (options["eventName"] as? String) ?? ""
            if !eventName.isEmpty {
                var set = eventListeners[eventName] ?? []
                set.insert(callbackId)
                eventListeners[eventName] = set
                if eventName == "notificationTap", let pending = pendingConversationTapId {
                    pendingConversationTapId = nil
                    emitPluginEvent(eventName: "notificationTap", data: ["conversationId": pending])
                }
            }

        case "removeListener":
            let eventName = (options["eventName"] as? String) ?? ""
            let targetCallbackId = (options["callbackId"] as? String) ?? ""
            if !eventName.isEmpty, !targetCallbackId.isEmpty {
                eventListeners[eventName]?.remove(targetCallbackId)
            }
            resolveBridge(callbackId: callbackId, data: [:])

        case "showNotification":
            let title = (options["title"] as? String) ?? "奶龙方舟"
            let bodyText = (options["body"] as? String) ?? ""
            let cid = (options["conversationId"] as? String) ?? ""
            NotificationHelper.shared.showAlert(title: title, body: bodyText, conversationId: cid)
            resolveBridge(callbackId: callbackId, data: [:])

        case "getUpdateState":
            resolveBridge(callbackId: callbackId, data: AppUpdater.shared.getStateDictionary())

        case "checkForUpdate":
            let silent = (options["silent"] as? Bool) ?? false
            AppUpdater.shared.checkForUpdate(silent: silent)
            resolveBridge(callbackId: callbackId, data: [:])

        case "downloadAndInstallUpdate":
            AppUpdater.shared.openUpdatePage()
            resolveBridge(callbackId: callbackId, data: [:])

        default:
            rejectBridge(callbackId: callbackId, message: "UNIMPLEMENTED")
        }
    }

    // MARK: - Native Actions

    private func presentQrScanner(completion: @escaping (String?) -> Void) {
        let scanner = QrScannerViewController()
        scanner.modalPresentationStyle = .fullScreen
        scanner.onResult = completion
        present(scanner, animated: true)
    }

    private func setSystemBars(light: Bool) {
        isLightBars = light
        applyThemeBackground()
        setNeedsStatusBarAppearanceUpdate()
    }

    private func applyThemeBackground() {
        let bg: UIColor
        if isLightBars {
            bg = inRemoteWorkbench
                ? UIColor.white
                : UIColor(red: 246/255.0, green: 248/255.0, blue: 252/255.0, alpha: 1.0)
        } else {
            bg = inRemoteWorkbench
                ? UIColor(red: 11/255.0, green: 12/255.0, blue: 14/255.0, alpha: 1.0)
                : UIColor(red: 9/255.0, green: 11/255.0, blue: 16/255.0, alpha: 1.0)
        }
        view.backgroundColor = bg
        view.window?.backgroundColor = bg
    }

    private func openRemoteWorkbench(url: URL, pin: String, hostName: String) {
        trustedHost = url.host ?? ""
        trustedPin = pin
        connectedHostName = hostName
        inRemoteWorkbench = true
        NotificationHelper.shared.activeHostLabel = hostName

        applyThemeBackground()
        installBridgeUserScripts()
        webView.load(URLRequest(url: url))
    }

    private func returnToHostPicker(disconnect: Bool) {
        if disconnect {
            socketManager.disconnectAll()
        }
        trustedHost = ""
        trustedPin = ""
        inRemoteWorkbench = false
        webView?.readerSelectionActive = false
        eventListeners.removeAll()
        applyThemeBackground()
        installBridgeUserScripts()

        let query = disconnect ? "pick=1&disconnect=1" : "pick=1"
        localServer.ensureRunning { [weak self] baseURL in
            guard let self = self, let baseURL = baseURL else { return }
            var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            comps?.query = query
            if let target = comps?.url {
                self.webView.load(URLRequest(url: target))
            }
        }
    }

    private func dispatchNotificationTap(conversationId: String) {
        if let listeners = eventListeners["notificationTap"], !listeners.isEmpty {
            emitPluginEvent(eventName: "notificationTap", data: ["conversationId": conversationId])
        } else {
            pendingConversationTapId = conversationId
        }
    }

    // MARK: - JS Evaluators

    private func resolveBridge(callbackId: String, data: [String: Any]) {
        sendFromNative([
            "callbackId": callbackId,
            "success": true,
            "data": data
        ])
    }

    private func rejectBridge(callbackId: String, message: String) {
        sendFromNative([
            "callbackId": callbackId,
            "success": false,
            "error": ["message": message]
        ])
    }

    private func emitPluginEvent(eventName: String, data: [String: Any]) {
        guard let callbacks = eventListeners[eventName], !callbacks.isEmpty else { return }
        for callbackId in callbacks {
            sendFromNative([
                "callbackId": callbackId,
                "success": true,
                "save": true,
                "data": data
            ])
        }
    }

    private func sendFromNative(_ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        let js = "window.Capacitor && window.Capacitor.fromNative && window.Capacitor.fromNative(\(json));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private static let viewportLockScript = """
    (() => {
      if (window.__nlIOSViewportLocked) return;
      window.__nlIOSViewportLocked = true;

      const viewport = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, minimum-scale=1.0, user-scalable=no, viewport-fit=cover';
      const style = document.createElement('style');
      style.id = 'nl-ios-viewport';
      style.textContent = `
        html, body {
          position: fixed !important;
          inset: 0 !important;
          overflow: hidden !important;
          touch-action: manipulation;
          overscroll-behavior: none;
          -webkit-text-size-adjust: 100%;
        }
        @media (pointer: coarse) {
          input, textarea, select, [contenteditable="true"], html:root[data-theme] .composer-card .input-editor {
            font-size: max(16px, 1em) !important;
          }
        }`;

      // The parser can create the head and its own viewport after document start.
      const observer = new MutationObserver(lockViewport);
      function lockViewport() {
        const head = document.head;
        if (!head) return;
        observer.disconnect();
        const metas = head.querySelectorAll('meta[name="viewport" i]');
        if (!metas.length) {
          const meta = document.createElement('meta');
          meta.name = 'viewport';
          meta.content = viewport;
          head.appendChild(meta);
        }
        metas.forEach(meta => { if (meta.content !== viewport) meta.content = viewport; });
        if (style.parentNode !== head) head.appendChild(style);
        observer.observe(head, { childList: true, subtree: true, attributeFilter: ['name', 'content'] });
      }
      if (document.head) lockViewport();
      else observer.observe(document, { childList: true, subtree: true });

      for (const type of ['gesturestart', 'gesturechange', 'gestureend']) {
        document.addEventListener(type, e => e.preventDefault(), { passive: false });
      }
      document.addEventListener('touchmove', e => {
        if (e.touches && e.touches.length > 1) e.preventDefault();
      }, { passive: false });

      function pinTop() {
        if (window.scrollX || window.scrollY) window.scrollTo(0, 0);
        if (document.documentElement?.scrollTop) document.documentElement.scrollTop = 0;
        if (document.body?.scrollTop) document.body.scrollTop = 0;
      }
      window.addEventListener('scroll', pinTop);
      window.visualViewport?.addEventListener('scroll', pinTop);
      window.visualViewport?.addEventListener('resize', pinTop);
      document.addEventListener('focusin', () => [0, 120, 320].forEach(ms => setTimeout(pinTop, ms)), true);
      document.addEventListener('focusout', () => [60, 260].forEach(ms => setTimeout(pinTop, ms)), true);
      pinTop();
    })();
    """

    private static let chatComposerBridgeScript = """
    (() => {
      if (window.__nlIOSChatComposerBridgeInstalled) return;
      window.__nlIOSChatComposerBridgeInstalled = true;

      let lastSent = false;

      function asElement(node) {
        if (!node) return null;
        return node.nodeType === 1 ? node : node.parentElement || null;
      }

      function isChatComposer(node) {
        const el = asElement(node);
        const editor = el && el.closest ? el.closest('.composer-card .input-editor') : null;
        return Boolean(editor && editor.isContentEditable && !editor.classList.contains('disabled'));
      }

      function isOtherFormControl(node) {
        const el = asElement(node);
        if (!el || !el.closest || isChatComposer(el)) return false;
        const ctrl = el.closest('input, textarea, select, [contenteditable="true"], [contenteditable=""]');
        if (!ctrl || ctrl.disabled || ctrl.readOnly) return false;
        if (ctrl.tagName === 'INPUT') {
          const type = (ctrl.type || 'text').toLowerCase();
          if (['button', 'submit', 'reset', 'checkbox', 'radio', 'file', 'range', 'color', 'hidden'].includes(type)) {
            return false;
          }
        }
        return true;
      }

      function syncChatComposer(active) {
        const next = Boolean(active);
        if (next === lastSent) return;
        lastSent = next;
        try {
          window.webkit.messageHandlers.mobileHost.postMessage({
            action: 'setChatComposerActive',
            active: next
          });
        } catch (e) {}
      }

      document.addEventListener('touchstart', (e) => {
        if (isChatComposer(e.target)) {
          syncChatComposer(true);
        } else if (isOtherFormControl(e.target)) {
          syncChatComposer(false);
        }
      }, { passive: true, capture: true });

      document.addEventListener('touchcancel', () => {
        syncChatComposer(isChatComposer(document.activeElement));
      }, { passive: true, capture: true });

      document.addEventListener('focusin', (e) => {
        syncChatComposer(isChatComposer(document.activeElement) || isChatComposer(e.target));
      }, true);

      document.addEventListener('focusout', (e) => {
        syncChatComposer(isChatComposer(e.relatedTarget));
      }, true);

      window.addEventListener('pagehide', () => syncChatComposer(false));

      window.__nlIOSDismissChatComposerAt = (x, y) => {
        const active = document.activeElement;
        if (!isChatComposer(active)) return false;
        const sel = window.getSelection ? window.getSelection() : null;
        if (sel && !sel.isCollapsed) return false;
        const target = asElement(document.elementFromPoint ? document.elementFromPoint(x, y) : null);
        if (!target || active.contains(target)) return false;
        const inMessageArea = Boolean(
          target.closest('.message-list, .message-scroll-area, .messages-container') ||
          (target.closest('.chat-view') && !target.closest('.input-area, .composer-card, .chat-header, .ag-topbar'))
        );
        if (!inMessageArea) return false;
        if (target.closest(
          '.input-area, .composer-card, [role="dialog"], .modal, .drawer, .popover, .dropdown, button, a, input, textarea, select, label, summary, [contenteditable="true"], [contenteditable=""], [role="button"], [role="link"], [role="menuitem"], [role="option"], [role="tab"], [role="slider"], img, video, audio'
        )) {
          return false;
        }
        active.blur();
        return true;
      };
    })();
    """

    private static let edgeToEdgeSafeAreaCSS = """
    html body .ag-shell .ag-topbar,
    html body .ag-topbar {
      box-sizing: border-box !important;
      padding-top: var(--nl-safe-top, env(safe-area-inset-top, 0px)) !important;
      height: calc(44px + var(--nl-safe-top, env(safe-area-inset-top, 0px))) !important;
    }
    html body .ag-shell .ag-sidebar {
      box-sizing: border-box !important;
      padding-top: calc(10px + var(--nl-safe-top, env(safe-area-inset-top, 0px))) !important;
      padding-bottom: calc(12px + var(--nl-safe-bottom, env(safe-area-inset-bottom, 0px))) !important;
    }
    @media (max-width: 768px) {
      html body .right-drawer-col:not(.is-bg-mounted) {
        box-sizing: border-box !important;
        border-radius: 0 !important;
        padding-top: var(--nl-safe-top, env(safe-area-inset-top, 0px)) !important;
        padding-bottom: var(--nl-safe-bottom, env(safe-area-inset-bottom, 0px)) !important;
      }
    }
    html body .image-lightbox-overlay,
    html body .mermaid-zoom-overlay,
    html body .drawer[data-v-96403b56] {
      box-sizing: border-box !important;
      padding-top: var(--nl-safe-top, env(safe-area-inset-top, 0px)) !important;
      padding-bottom: var(--nl-safe-bottom, env(safe-area-inset-bottom, 0px)) !important;
    }
    """

    private func cssSafeInsetValue(_ inset: CGFloat, fallbackEnv: String) -> String {
        if inset > 0 {
            return String(format: "%.1fpx", inset)
        }
        return "env(\(fallbackEnv), 0px)"
    }

    private func pushSafeAreaToWebViewIfChanged() {
        let top = effectiveTopInset
        let bottom = view.safeAreaInsets.bottom
        let ime = currentImeBottom
        let key = String(format: "%.1f|%.1f|%.1f", top, bottom, ime)
        guard key != lastPushedSafeAreaKey else { return }
        pushSafeAreaToWebView(force: true)
    }

    private func pushSafeAreaToWebView(force: Bool = false) {
        let top = effectiveTopInset
        let bottom = view.safeAreaInsets.bottom
        let ime = currentImeBottom
        let key = String(format: "%.1f|%.1f|%.1f", top, bottom, ime)
        if !force && key == lastPushedSafeAreaKey {
            return
        }
        lastPushedSafeAreaKey = key

        let topValue = cssSafeInsetValue(top, fallbackEnv: "safe-area-inset-top")
        let bottomValue = cssSafeInsetValue(bottom, fallbackEnv: "safe-area-inset-bottom")
        let imeValue = String(format: "%.1fpx", ime)
        let cssJson = jsonStringLiteral(Self.edgeToEdgeSafeAreaCSS)
        let js = """
        (function(){
          var r=document.documentElement&&document.documentElement.style;
          if(r){
            r.setProperty('--nl-safe-top','\(topValue)');
            r.setProperty('--nl-safe-bottom','\(bottomValue)');
            r.setProperty('--nl-ime-bottom','\(imeValue)');
          }
          var p=document.head||document.documentElement;
          if(p){
            var s=document.getElementById('nl-ios-edge-safe-area');
            if(!s){
              s=document.createElement('style');
              s.id='nl-ios-edge-safe-area';
              s.textContent=\(cssJson);
              p.appendChild(s);
            }else if(p.lastElementChild!==s){
              p.appendChild(s);
            }
          }
        })();
        """
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    private func pushUpdaterStateToWebView(_ state: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: state),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        let js = "(function(s){try{window.__nailongMobileUpdaterState=s;window.dispatchEvent(new CustomEvent('nailong-mobile-updater',{detail:s}));}catch(e){}})(\(json));"
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    private func jsonStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let arr = String(data: data, encoding: .utf8),
              arr.count >= 2 else {
            return "\"\""
        }
        return String(arr.dropFirst().dropLast())
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if !trustedPin.isEmpty && !trustedHost.isEmpty {
            let (disposition, credential) = CertificatePinning.evaluate(
                challenge: challenge,
                expectedPin: trustedPin,
                expectedHost: trustedHost
            )
            completionHandler(disposition, credential)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        if let scheme = url.scheme?.lowercased(), scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }

        // Handle fallback redirect /?pick=1 from remote workbench back to local Host Picker
        if inRemoteWorkbench,
           let host = url.host, host.lowercased() == trustedHost.lowercased(),
           url.path == "/",
           let query = url.query, query.contains("pick=1") {
            returnToHostPicker(disconnect: query.contains("disconnect=1"))
            decisionHandler(.cancel)
            return
        }

        if navigationAction.targetFrame == nil {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        self.webView?.readerSelectionActive = false
        self.webView?.suppressFormAccessoryBar = false
        pushSafeAreaToWebView(force: true)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pushSafeAreaToWebView(force: true)
        pushUpdaterStateToWebView(AppUpdater.shared.getStateDictionary())
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        if inRemoteWorkbench {
            let alert = UIAlertController(
                title: "无法加载电脑工作台",
                message: error.localizedDescription,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in
                self?.webView.reload()
            })
            alert.addAction(UIAlertAction(title: "切换电脑", style: .cancel) { [weak self] _ in
                self?.returnToHostPicker(disconnect: false)
            })
            present(alert, animated: true)
        }
    }

    // MARK: - WKUIDelegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = defaultText
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(alert.textFields?.first?.text) })
        present(alert, animated: true)
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}
