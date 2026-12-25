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
        var latencyP50Ms: Double = 0
        var latencyP95Ms: Double = 0
    }

    var metricsProvider: (() -> Snapshot)?
    #if DEBUG
    var onRequestInkFeelDebug: (() -> Void)?
    #endif

    private let label = UILabel()
    private var timer: Timer?
    private var frameCount = 0
    private var lastSampleTime: CFTimeInterval = 0
    private var measuredFPS: Int = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true

        SFDesignTokens.addGlass(to: self, shape: .rounded(18))
        accessibilityIdentifier = "workspace.metrics"
        isAccessibilityElement = true
        accessibilityLabel = "性能监控"

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        label.textColor = .label
        label.numberOfLines = 0
        label.text = "-- FPS   瓦片 --/--\n内存 -- MB   ONNX --   WAL --\n延迟 P50 -- / P95 -- ms"
        addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        addGestureRecognizer(pan)
        #if DEBUG
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleDebugLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(longPress)
        #endif
    }

    #if DEBUG
    @objc private func handleDebugLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        onRequestInkFeelDebug?()
    }
    #endif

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
        let latencyLine: String
        if snap.latencyP50Ms > 0 || snap.latencyP95Ms > 0 {
            latencyLine = String(format: "延迟 P50 %.1f / P95 %.1f ms", snap.latencyP50Ms, snap.latencyP95Ms)
        } else {
            latencyLine = "延迟 P50 -- / P95 -- ms"
        }
        label.text = String(
            format: "%d FPS   瓦片 %d/%d   PDF %d\n内存 %.0f MB%@   ONNX %@   WAL %@\n%@",
            measuredFPS,
            snap.activeTiles,
            snap.tileCapacity,
            snap.pdfTiles,
            footprintMB,
            memWarn,
            onnxText,
            walStr,
            latencyLine
        )
        label.textColor = footprintMB >= 1800 ? .systemOrange : .label
        accessibilityValue = label.text
    }

    private var dragOffset: CGPoint?

    // The constraints define the default anchor. A transform keeps a dragged HUD in
    // place when the next sample changes its intrinsic content size.
    func position(from anchor: CGPoint, within safe: CGRect, avoiding dock: CGRect) {
        let offset = dragOffset ?? .zero
        var frame = CGRect(origin: CGPoint(x: anchor.x + offset.x, y: anchor.y + offset.y), size: bounds.size)
        if dragOffset == nil && frame.intersects(dock) {
            if dock.width > dock.height {
                frame.origin.y = dock.maxY + 8
            } else {
                frame.origin.x = dock.maxX + 8
            }
        }
        let x = max(safe.minX + 8, min(frame.minX, safe.maxX - bounds.width - 8))
        let y = max(safe.minY + 8, min(frame.minY, safe.maxY - bounds.height - 8))
        let next = CGAffineTransform(translationX: x - anchor.x, y: y - anchor.y)
        if transform != next { transform = next }
    }

    @objc private func handleDrag(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let t = gr.translation(in: host)
        gr.setTranslation(.zero, in: host)
        dragOffset = CGPoint(x: transform.tx + t.x, y: transform.ty + t.y)
        host.setNeedsLayout()
    }
}
