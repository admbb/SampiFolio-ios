import UIKit
import AVFoundation
import SFUIKitDesign

/// Lightweight pure-UIKit QR code scanner (`AVCaptureSession`) for joining LAN collaboration rooms.
/// Safely handles camera permission denial and simulators without crashing.
final class CollabQRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeScanned: ((String) -> Void)?

    private let captureSession = AVCaptureSession()
    private let captureQueue = DispatchQueue(label: "com.sampifolio.collab.scanner")
    private var isVisible = false
    private var requestingAccess = false
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let hintContainer = UIView()
    private let hintLabel = UILabel()
    private var didEmit = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "扫码加入协作房间"
        view.backgroundColor = .black

        hintContainer.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        hintContainer.layer.cornerRadius = SFDesignTokens.cornerCard
        hintContainer.layer.cornerCurve = .continuous
        hintContainer.clipsToBounds = true
        hintContainer.translatesAutoresizingMaskIntoConstraints = false

        hintLabel.text = "将相机对准房主 iPad 上的协作二维码"
        hintLabel.textColor = .white
        hintLabel.font = .preferredFont(forTextStyle: .headline)
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintContainer.addSubview(hintLabel)
        view.addSubview(hintContainer)

        NSLayoutConstraint.activate([
            hintLabel.topAnchor.constraint(equalTo: hintContainer.topAnchor, constant: 10),
            hintLabel.bottomAnchor.constraint(equalTo: hintContainer.bottomAnchor, constant: -10),
            hintLabel.leadingAnchor.constraint(equalTo: hintContainer.leadingAnchor, constant: 16),
            hintLabel.trailingAnchor.constraint(equalTo: hintContainer.trailingAnchor, constant: -16),

            hintContainer.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            hintContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            hintContainer.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            hintContainer.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            hintContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisible = true
        guard !didEmit, !requestingAccess else { return }
        if previewLayer != nil { startSession() }
        else { requestCameraAndStart() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updatePreviewOrientation()
    }

    private func updatePreviewOrientation() {
        guard let connection = previewLayer?.connection else { return }
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        let videoOrientation: AVCaptureVideoOrientation
        switch orientation {
        case .landscapeLeft: videoOrientation = .landscapeLeft
        case .landscapeRight: videoOrientation = .landscapeRight
        case .portraitUpsideDown: videoOrientation = .portraitUpsideDown
        default: videoOrientation = .portrait
        }
        if connection.isVideoOrientationSupported {
            connection.videoOrientation = videoOrientation
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        stopSession()
    }

    deinit {
        let session = captureSession
        captureQueue.async { if session.isRunning { session.stopRunning() } }
    }

    private func requestCameraAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureSession()
        case .notDetermined:
            requestingAccess = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    self?.requestingAccess = false
                    guard self?.isVisible == true else { return }
                    if granted {
                        self?.configureSession()
                    } else {
                        self?.showUnavailable("未授予相机权限，请在「系统设置 → SampiFolio」中开启相机，或返回使用「粘贴二维码信息」。")
                    }
                }
            }
        default:
            showUnavailable("无法访问相机，请在「系统设置 → SampiFolio」中开启相机权限。")
        }
    }

    private func configureSession() {
        guard let device = AVCaptureDevice.default(for: .video) else {
            showUnavailable("当前设备没有可用摄像头（模拟器可返回点击「粘贴二维码信息」）。")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard captureSession.canAddInput(input) else {
                showUnavailable("无法初始化摄像头输入。")
                return
            }
            captureSession.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard captureSession.canAddOutput(output) else {
                showUnavailable("无法初始化二维码识别器。")
                return
            }
            captureSession.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            guard output.availableMetadataObjectTypes.contains(.qr) else {
                showUnavailable("当前摄像头不支持二维码识别。")
                return
            }
            output.metadataObjectTypes = [.qr]

            let preview = AVCaptureVideoPreviewLayer(session: captureSession)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.insertSublayer(preview, below: hintContainer.layer)
            previewLayer = preview
            updatePreviewOrientation()

            let guide = UIView()
            SFDesignTokens.setBorder(guide, color: SFDesignTokens.accent, width: guide.layer.borderWidth)
            guide.layer.borderWidth = 2.5
            guide.layer.cornerRadius = 18
            guide.isUserInteractionEnabled = false
            guide.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(guide)
            let guideCenterY = guide.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor, constant: -16)
            guideCenterY.priority = .defaultLow
            let preferredSize = guide.heightAnchor.constraint(equalToConstant: 240)
            preferredSize.priority = .defaultHigh
            NSLayoutConstraint.activate([
                guide.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
                guideCenterY,
                guide.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
                guide.bottomAnchor.constraint(lessThanOrEqualTo: hintContainer.topAnchor, constant: -16),
                guide.widthAnchor.constraint(equalTo: guide.heightAnchor),
                guide.heightAnchor.constraint(lessThanOrEqualToConstant: 240),
                preferredSize
            ])

            startSession()
        } catch {
            showUnavailable("启动相机失败：\(error.localizedDescription)")
        }
    }

    // Always enqueue stop, even when a preceding start has not finished yet.
    private func startSession() {
        let session = captureSession
        captureQueue.async { if !session.isRunning { session.startRunning() } }
    }

    private func stopSession() {
        let session = captureSession
        captureQueue.async { if session.isRunning { session.stopRunning() } }
    }

    private func showUnavailable(_ message: String) {
        hintLabel.text = message
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard isVisible, !didEmit,
              let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              readable.type == .qr,
              let value = readable.stringValue,
              !value.isEmpty else { return }
        didEmit = true
        stopSession()
        let callback = onCodeScanned
        dismiss(animated: true) {
            callback?(value)
        }
    }
}
