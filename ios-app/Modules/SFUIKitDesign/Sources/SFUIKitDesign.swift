import UIKit

/// Pure UIKit design tokens aligned with Android `GeminiDesignTokens` (zero SwiftUI).
public enum SFDesignTokens {
    public static let cornerPill: CGFloat = 20
    public static let cornerPanel: CGFloat = 18
    public static let accentBlue = UIColor(red: 0.16, green: 0.42, blue: 0.96, alpha: 1.0)
    public static let surfaceLight = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
    public static let surfaceDark = UIColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 0.88)
    public static let inkPalette: [UInt32] = [
        0xFF0F172A, // 曜石黑
        0xFF1D4ED8, // 教学蓝
        0xFFDC2626, // 批注红
        0xFF059669, // 松针绿
        0xFFD97706, // 琥珀橙
        0xFF7C3AED, // 鸢尾紫
        0xFFFFFFFF  // 黑板粉笔白
    ]
}

/// Pure UIKit floating pill container with continuous corner curve and subtle elevation.
public final class SFFloatingPillView: UIView {
    public let contentStack = UIStackView()

    public init(axis: NSLayoutConstraint.Axis = .horizontal) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = SFDesignTokens.surfaceLight
        layer.cornerRadius = SFDesignTokens.cornerPill
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.black.withAlphaComponent(0.08).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 6)

        contentStack.axis = axis
        contentStack.alignment = .center
        contentStack.spacing = 6
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            contentStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}
