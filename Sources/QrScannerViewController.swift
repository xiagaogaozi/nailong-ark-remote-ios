import AVFoundation
import CoreImage
import PhotosUI
import UIKit

final class QrScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate, PHPickerViewControllerDelegate {
    var onResult: ((String?) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.nailong.ark.remote.qr.session")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var videoDevice: AVCaptureDevice?
    private var didDeliverResult = false
    private var isTorchOn = false
    private var currentZoom: CGFloat = 1.0
    private var pinchStartZoom: CGFloat = 1.0

    private let overlayView = ViewfinderOverlayView()
    private let statusLabel = UILabel()
    private let torchButton = UIButton(type: .system)
    private let zoomButton = UIButton(type: .system)
    private let galleryButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    override var preferredStatusBarStyle: UIStatusBarStyle {
        .lightContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupUI()
        setupGestures()
        checkCameraPermissionAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        overlayView.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        overlayView.stopScanningAnimation()
        stopSession()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        overlayView.startScanningAnimation()
    }

    private func setupUI() {
        overlayView.backgroundColor = .clear
        overlayView.isUserInteractionEnabled = false
        view.addSubview(overlayView)

        let titleLabel = UILabel()
        titleLabel.text = "扫描方舟配对码"
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)), for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        closeButton.layer.cornerRadius = 19
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        view.addSubview(closeButton)

        statusLabel.text = "将电脑端「手机远程」二维码放入框内"
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.82)
        statusLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        configurePillButton(torchButton, title: "手电筒", systemImage: "flashlight.off.fill", action: #selector(handleToggleTorch))
        configurePillButton(zoomButton, title: "1.0x", systemImage: "magnifyingglass", action: #selector(handleToggleZoom))
        configurePillButton(galleryButton, title: "相册", systemImage: "photo.on.rectangle", action: #selector(handleOpenGallery))

        let bottomStack = UIStackView(arrangedSubviews: [torchButton, zoomButton, galleryButton])
        bottomStack.axis = .horizontal
        bottomStack.spacing = 12
        bottomStack.distribution = .fillEqually
        bottomStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomStack)

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            closeButton.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 38),
            closeButton.heightAnchor.constraint(equalToConstant: 38),

            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            bottomStack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            bottomStack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
            bottomStack.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -24),
            bottomStack.heightAnchor.constraint(equalToConstant: 46),

            statusLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
            statusLabel.bottomAnchor.constraint(equalTo: bottomStack.topAnchor, constant: -24)
        ])
    }

    private func configurePillButton(_ button: UIButton, title: String, systemImage: String, action: Selector) {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: systemImage)
        config.imagePadding = 6
        config.baseBackgroundColor = UIColor.black.withAlphaComponent(0.55)
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13.5, weight: .medium)
            return out
        }
        button.configuration = config
        button.layer.borderWidth = 1
        button.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        button.layer.cornerRadius = 23
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func setupGestures() {
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        view.addGestureRecognizer(pinch)
    }

    private func checkCameraPermissionAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startCameraSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.startCameraSession()
                    } else {
                        self?.showNoCameraHint()
                    }
                }
            }
        default:
            showNoCameraHint()
        }
    }

    private func showNoCameraHint() {
        statusLabel.text = "未获得相机权限，可点击下方「相册」识别二维码截图，或前往系统设置开启相机"
        torchButton.isEnabled = false
        zoomButton.isEnabled = false
    }

    private func startCameraSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .high

            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async {
                    self.statusLabel.text = "当前设备无法打开后置相机，可使用「相册」识别二维码"
                }
                return
            }

            self.videoDevice = device
            self.session.addInput(input)

            let output = AVCaptureMetadataOutput()
            if self.session.canAddOutput(output) {
                self.session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
                output.metadataObjectTypes = [.qr]
            }

            self.session.commitConfiguration()

            DispatchQueue.main.async {
                let preview = AVCaptureVideoPreviewLayer(session: self.session)
                preview.videoGravity = .resizeAspectFill
                preview.frame = self.view.bounds
                self.view.layer.insertSublayer(preview, at: 0)
                self.previewLayer = preview
            }

            self.session.startRunning()
        }
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.isTorchOn, let dev = self.videoDevice, dev.hasTorch {
                try? dev.lockForConfiguration()
                dev.torchMode = .off
                dev.unlockForConfiguration()
            }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    @objc private func handleClose() {
        deliver(nil)
    }

    @objc private func handleToggleTorch() {
        guard let dev = videoDevice, dev.hasTorch else { return }
        isTorchOn.toggle()
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                try dev.lockForConfiguration()
                dev.torchMode = self.isTorchOn ? .on : .off
                dev.unlockForConfiguration()
            } catch {
                self.isTorchOn = false
            }
            DispatchQueue.main.async {
                var cfg = self.torchButton.configuration
                cfg?.image = UIImage(systemName: self.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                cfg?.baseBackgroundColor = self.isTorchOn
                    ? UIColor.systemBlue.withAlphaComponent(0.75)
                    : UIColor.black.withAlphaComponent(0.55)
                self.torchButton.configuration = cfg
            }
        }
    }

    @objc private func handleToggleZoom() {
        let next: CGFloat = currentZoom < 1.8 ? 2.0 : 1.0
        applyZoom(next)
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            pinchStartZoom = currentZoom
        case .changed:
            applyZoom(pinchStartZoom * recognizer.scale)
        default:
            break
        }
    }

    private func applyZoom(_ target: CGFloat) {
        guard let dev = videoDevice else { return }
        let clamped = max(1.0, min(target, min(dev.activeFormat.videoMaxZoomFactor, 5.0)))
        currentZoom = clamped
        sessionQueue.async {
            do {
                try dev.lockForConfiguration()
                dev.videoZoomFactor = clamped
                dev.unlockForConfiguration()
            } catch {}
        }
        var cfg = zoomButton.configuration
        cfg?.title = String(format: "%.1fx", clamped)
        zoomButton.configuration = cfg
    }

    @objc private func handleOpenGallery() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    // MARK: - AVCaptureMetadataOutputObjectsDelegate

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !didDeliverResult else { return }
        for obj in metadataObjects {
            if let readable = obj as? AVMetadataMachineReadableCodeObject,
               let value = readable.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                let generator = UIImpactFeedbackGenerator(style: .medium)
                generator.impactOccurred()
                deliver(value)
                return
            }
        }
    }

    // MARK: - PHPickerViewControllerDelegate

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.canLoadObject(ofClass: UIImage.self) else {
            return
        }

        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let self = self,
                  let image = object as? UIImage,
                  let ciImage = CIImage(image: image) else {
                DispatchQueue.main.async {
                    self?.statusLabel.text = "未能读取所选图片，请重试"
                }
                return
            }

            let detector = CIDetector(
                ofType: CIDetectorTypeQRCode,
                context: nil,
                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
            )
            let features = detector?.features(in: ciImage) as? [CIQRCodeFeature] ?? []
            if let value = features.compactMap({ $0.messageString?.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
                DispatchQueue.main.async {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.impactOccurred()
                    self.deliver(value)
                }
            } else {
                DispatchQueue.main.async {
                    self.statusLabel.text = "所选图片中未识别到二维码，请重新选择"
                }
            }
        }
    }

    private func deliver(_ url: String?) {
        guard !didDeliverResult else { return }
        didDeliverResult = true
        stopSession()
        let callback = onResult
        onResult = nil
        dismiss(animated: true) {
            callback?(url)
        }
    }
}

private final class ViewfinderOverlayView: UIView {
    private let scanLine = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        scanLine.colors = [
            UIColor.clear.cgColor,
            UIColor(red: 91/255.0, green: 140/255.0, blue: 1.0, alpha: 0.9).cgColor,
            UIColor.clear.cgColor
        ]
        scanLine.startPoint = CGPoint(x: 0, y: 0.5)
        scanLine.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(scanLine)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var scanRect: CGRect {
        let side = min(bounds.width * 0.68, 280)
        return CGRect(
            x: (bounds.width - side) / 2.0,
            y: (bounds.height - side) / 2.0 - 24,
            width: side,
            height: side
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
        let box = scanRect
        scanLine.frame = CGRect(x: box.minX + 12, y: box.minY + 12, width: box.width - 24, height: 2.5)
    }

    func startScanningAnimation() {
        scanLine.removeAnimation(forKey: "scanMove")
        let box = scanRect
        let anim = CABasicAnimation(keyPath: "position.y")
        anim.fromValue = box.minY + 14
        anim.toValue = box.maxY - 14
        anim.duration = 2.0
        anim.repeatCount = .infinity
        anim.autoreverses = true
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        scanLine.add(anim, forKey: "scanMove")
    }

    func stopScanningAnimation() {
        scanLine.removeAnimation(forKey: "scanMove")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let box = scanRect

        ctx.setFillColor(UIColor.black.withAlphaComponent(0.55).cgColor)
        ctx.fill(rect)

        let clearPath = UIBezierPath(roundedRect: box, cornerRadius: 18)
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        clearPath.fill()
        ctx.restoreGState()

        let cornerLen: CGFloat = 26
        let accent = UIColor(red: 91/255.0, green: 140/255.0, blue: 1.0, alpha: 1.0)
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(3.5)
        ctx.setLineCap(.round)

        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: box.minX, y: box.minY + cornerLen), CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.minX + cornerLen, y: box.minY)),
            (CGPoint(x: box.maxX - cornerLen, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.minY + cornerLen)),
            (CGPoint(x: box.maxX, y: box.maxY - cornerLen), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.maxX - cornerLen, y: box.maxY)),
            (CGPoint(x: box.minX + cornerLen, y: box.maxY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY - cornerLen))
        ]
        for (p1, p2, p3) in corners {
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.addLine(to: p3)
            ctx.strokePath()
        }
    }
}
