import UIKit
import SFUIKitDesign

/// Compact draggable developer HUD showing live FPS, allocated Metal tiles,
/// physical memory footprint (`phys_footprint`), ONNX session residency, and WAL file size.
/// Incurs zero timer overhead while hidden.
final class PerformanceHUDView: UIView {
    struct Snapshot {
        let activeTiles: Int
        let tileCapacity: Int
        let pdfTiles: Int
        let onnxResident: Bool
        let walBytes: Int64
    }

    var metricsProvider: (() -> Snapshot)?

    private let label = UILabel()
    private var timer: Timer?
    private var frameCount = 0
    private var lastSampleTime: CFTimeInterval = 0
    private var measuredFPS: Int = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true

        backgroundColor = UIColor.black.withAlphaComponent(0.76)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.6
        layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.22, radius: 10, offsetY: 4)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        label.textColor = UIColor(red: 0.72, green: 0.96, blue: 0.80, alpha: 1.0)
        label.numberOfLines = 2
        label.text = "FPS -- · Tiles --/--\nMem -- MB · ONNX -- · WAL --"
        addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        stopTimer()
    }

    func recordRenderedFrame() {
        guard !isHidden else { return }
        frameCount += 1
    }

    func setVisible(_ visible: Bool) {
        isHidden = !visible
        if visible {
            frameCount = 0
            lastSampleTime = CACurrentMediaTime()
            refreshNow()
            startTimer()
        } else {
            stopTimer()
        }
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshNow()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func refreshNow() {
        let now = CACurrentMediaTime()
        let dt = now - lastSampleTime
        if dt >= 0.4 {
            measuredFPS = Int((Double(frameCount) / dt).rounded())
            frameCount = 0
            lastSampleTime = now
        }
        let footprintMB = MemoryBudgetCoordinator.currentFootprintMB()
        let snap = metricsProvider?() ?? Snapshot(activeTiles: 0, tileCapacity: 256, pdfTiles: 0, onnxResident: false, walBytes: 0)
        let walStr: String
        if snap.walBytes >= 1_048_576 {
            walStr = String(format: "%.1f MB", Double(snap.walBytes) / 1_048_576.0)
        } else {
            walStr = "\(snap.walBytes / 1024) KB"
        }
        let onnxText = snap.onnxResident ? "驻留" : "空闲"
        let memWarn = footprintMB >= 1800 ? " ⚠" : ""
        label.text = String(
            format: "FPS %d · Tiles %d/%d (PDF %d)\nMem %.0f MB%@ · ONNX %@ · WAL %@",
            measuredFPS,
            snap.activeTiles,
            snap.tileCapacity,
            snap.pdfTiles,
            footprintMB,
            memWarn,
            onnxText,
            walStr
        )
    }

    @objc private func handleDrag(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let t = gr.translation(in: host)
        gr.setTranslation(.zero, in: host)
        center = CGPoint(
            x: max(bounds.width * 0.5 + 8, min(host.bounds.width - bounds.width * 0.5 - 8, center.x + t.x)),
            y: max(host.safeAreaInsets.top + bounds.height * 0.5 + 8, min(host.bounds.height - host.safeAreaInsets.bottom - bounds.height * 0.5 - 8, center.y + t.y))
        )
    }
}
