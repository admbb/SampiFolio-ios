import UIKit
import AVFoundation
import SFUIKitDesign

/// Lightweight pure-UIKit QR code scanner (`AVCaptureSession`) for joining LAN collaboration rooms.
/// Safely handles camera permission denial and simulators without crashing.
final class CollabQRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeScanned: ((String) -> Void)?

    private let captureSession = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let hintLabel = UILabel()
    private var didEmit = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "扫码加入协作房间"
        view.backgroundColor = .black

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )

        hintLabel.text = "将相机对准房主 iPad 上的协作二维码"
        hintLabel.textColor = .white
        hintLabel.font = .preferredFont(forTextStyle: .headline)
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        hintLabel.layer.cornerRadius = SFDesignTokens.cornerCard
        hintLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        hintLabel.clipsToBounds = true
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
        ])

        requestCameraAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
    }

    deinit {
        stopSession()
    }

    private func requestCameraAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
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
            output.metadataObjectTypes = [.qr]

            let preview = AVCaptureVideoPreviewLayer(session: captureSession)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.insertSublayer(preview, below: hintLabel.layer)
            previewLayer = preview

            let guide = UIView()
            guide.layer.borderColor = SFDesignTokens.accent.cgColor
            guide.layer.borderWidth = 2.5
            guide.layer.cornerRadius = 18
            guide.isUserInteractionEnabled = false
            guide.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(guide)
            NSLayoutConstraint.activate([
                guide.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                guide.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
                guide.widthAnchor.constraint(equalToConstant: 240),
                guide.heightAnchor.constraint(equalToConstant: 240)
            ])

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.captureSession.startRunning()
            }
        } catch {
            showUnavailable("启动相机失败：\(error.localizedDescription)")
        }
    }

    private func stopSession() {
        guard captureSession.isRunning else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.captureSession.stopRunning()
        }
    }

    private func showUnavailable(_ message: String) {
        hintLabel.text = message
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !didEmit,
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
