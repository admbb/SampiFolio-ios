import UIKit

/// A single material for settings, forms, compact palettes and confirmations.
@MainActor
public final class SFGlassPanelView: UIVisualEffectView {
    public init() {
        super.init(effect: nil)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "glass.panel"
        NotificationCenter.default.addObserver(self, selector: #selector(refreshMaterial),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshMaterial),
            name: SFDesignTokens.glassRefractionDidChangeNotification, object: nil)
        refreshMaterial()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            refreshMaterial()
        }
    }

    @objc private func refreshMaterial() {
        let opaque = UIAccessibility.isReduceTransparencyEnabled
        effect = opaque ? nil : SFDesignTokens.floatingControlEffect()
        contentView.backgroundColor = opaque ? SFDesignTokens.formBackground.resolvedColor(with: traitCollection) : .clear
        layer.cornerCurve = .continuous
        SFDesignTokens.configureGlassShape(self, shape: .rounded(SFDesignTokens.cornerPanel))
        if opaque {
            clipsToBounds = true
            layer.cornerRadius = SFDesignTokens.cornerPanel
        }
        let needsBorder = !SFDesignTokens.usesNativeGlass || opaque
        layer.borderWidth = needsBorder ? (1 / max(1, traitCollection.displayScale)) : 0
        layer.borderColor = needsBorder ? SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor : nil
    }
}

/// A controller with an optional extra action beside the close button.
@MainActor
public protocol SFPanelActionProviding: AnyObject {
    var panelAction: UIAction { get }
}

/// A controller that supplies its own opaque header & adaptive content height inside `SFGlassPanelController` (V20 §37.1).
@MainActor
public protocol SFCustomPanelContentProviding: AnyObject {
    var usesCustomPanelHeader: Bool { get }
    var preferredPanelHeight: CGFloat { get }
    var onPreferredPanelHeightChanged: ((CGFloat) -> Void)? { get set }
    var onRequestPanelDismiss: (() -> Void)? { get set }
}

@MainActor
public class SFGlassPanelController: UIViewController {
    private let panel = SFGlassPanelView()
    private let child: UIViewController?
    private let compactContent: UIView?
    private let panelWidth: CGFloat
    private weak var source: UIView?
    private var horizontal: NSLayoutConstraint?
    private var vertical: NSLayoutConstraint?
    private var heightConstraint: NSLayoutConstraint?
    private let heading = UILabel()
    private var titleObservation: NSKeyValueObservation?
    private let keepBackground: Bool

    public init(root: UIViewController, width: CGFloat = 808, keepBackground: Bool = false) {
        child = root
        compactContent = nil
        panelWidth = width
        self.keepBackground = keepBackground
        super.init(nibName: nil, bundle: nil)
        prepare()
    }

    public init(title: String, content: UIView, width: CGFloat = 396, source: UIView? = nil) {
        child = nil
        compactContent = content
        panelWidth = width
        keepBackground = false
        self.source = source
        super.init(nibName: nil, bundle: nil)
        self.title = title
        prepare()
    }

    private func prepare() {
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        view.tintColor = SFDesignTokens.accent
        let backdrop = UIControl()
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.16)
        backdrop.addAction(UIAction { [weak self] _ in self?.requestClose() }, for: .touchUpInside)
        view.addSubview(backdrop)
        view.addSubview(panel)

        let body = panel.contentView
        let content: UIView
        if let child {
            addChild(child)
            child.loadViewIfNeeded()
            if !keepBackground { child.view.backgroundColor = .clear }
            content = child.view
            heading.text = child.title
            titleObservation = child.observe(\.title, options: [.new]) { [weak self] _, change in
                let title = change.newValue ?? nil
                DispatchQueue.main.async { [weak self] in self?.heading.text = title }
            }
        } else if let compactContent {
            heading.text = title
            let scroll = UIScrollView()
            scroll.accessibilityIdentifier = "glass.scroll"
            scroll.keyboardDismissMode = .interactive
            scroll.contentInsetAdjustmentBehavior = .never
            compactContent.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(compactContent)
            let fit = scroll.heightAnchor.constraint(equalTo: compactContent.heightAnchor)
            fit.priority = UILayoutPriority(600)
            compactContent.setContentCompressionResistancePriority(.required, for: .vertical)
            NSLayoutConstraint.activate([
                compactContent.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                compactContent.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                compactContent.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                compactContent.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                compactContent.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
                fit
            ])
            content = scroll
        } else { return }

        heading.font = .preferredFont(forTextStyle: child == nil ? .title2 : .title1)
        heading.adjustsFontForContentSizeCategory = true
        heading.adjustsFontSizeToFitWidth = true
        heading.minimumScaleFactor = 0.68
        heading.accessibilityTraits = .header
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [heading])
        header.alignment = .center
        header.spacing = 10
        if let provider = child as? SFPanelActionProviding {
            let action = provider.panelAction
            let button = SFDesignTokens.button()
            button.setImage(action.image, for: .normal)
            SFDesignTokens.applyIconInteraction(to: button, tooltip: action.title)
            button.addAction(action, for: .touchUpInside)
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            header.addArrangedSubview(button)
        }
        let close = SFDesignTokens.makeGlassCircleHeaderButton(symbol: "xmark", accessibilityLabel: "关闭", accessibilityIdentifier: "glass.close") { [weak self] in
            self?.requestClose()
        }
        header.addArrangedSubview(close)
        header.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(header)
        content.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(content)

        let safe = view.safeAreaLayoutGuide
        let area = UILayoutGuide()
        view.addLayoutGuide(area)
        // A detached or resizing window can have a stale keyboard guide.
        // Always bound the usable area by the safe area, even before attachment.
        let keyboardLimit = area.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor)
        keyboardLimit.priority = UILayoutPriority(999)
        let fillSafeArea = area.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        fillSafeArea.priority = UILayoutPriority(751)
        let centerX = panel.centerXAnchor.constraint(equalTo: area.centerXAnchor)
        let centerY = panel.centerYAnchor.constraint(equalTo: area.centerYAnchor)
        horizontal = centerX
        vertical = centerY
        centerX.priority = .defaultLow
        centerY.priority = .defaultLow
        let customProvider = (child as? SFCustomPanelContentProviding).flatMap { $0.usesCustomPanelHeader ? $0 : nil }
        let width = panel.widthAnchor.constraint(equalToConstant: panelWidth)
        width.priority = UILayoutPriority(999)
        let preferredHeight = child?.preferredContentSize.height ?? 0
        let standardHeight: CGFloat = preferredHeight > 0 ? max(220, preferredHeight + 86) : 760
        let initialHeight: CGFloat = customProvider.map { max(220, $0.preferredPanelHeight) } ?? (child == nil ? 120 : standardHeight)
        let height = panel.heightAnchor.constraint(equalToConstant: initialHeight)
        height.priority = UILayoutPriority(child == nil ? 100 : 998)
        heightConstraint = height
        let inset: CGFloat = child == nil ? 20 : 6
        NSLayoutConstraint.activate([
            area.topAnchor.constraint(equalTo: safe.topAnchor),
            area.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor),
            keyboardLimit, fillSafeArea,
            area.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            area.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            centerX, centerY, width, height,
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: area.leadingAnchor, constant: 12),
            panel.trailingAnchor.constraint(lessThanOrEqualTo: area.trailingAnchor, constant: -12),
            panel.topAnchor.constraint(greaterThanOrEqualTo: area.topAnchor, constant: 12),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: area.bottomAnchor, constant: -12),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44)
        ])
        if let customProvider {
            header.isHidden = true
            panel.contentView.clipsToBounds = true
            panel.contentView.layer.cornerRadius = SFDesignTokens.cornerPanel
            panel.contentView.layer.cornerCurve = .continuous
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: body.topAnchor),
                content.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: body.trailingAnchor),
                content.bottomAnchor.constraint(equalTo: body.bottomAnchor)
            ])
            customProvider.onRequestPanelDismiss = { [weak self] in self?.requestClose() }
            customProvider.onPreferredPanelHeightChanged = { [weak self] next in
                guard let self, let hc = self.heightConstraint else { return }
                let clamped = max(220, next)
                if abs(hc.constant - clamped) > 0.5 {
                    hc.constant = clamped
                    self.view.setNeedsLayout()
                }
            }
        } else {
            NSLayoutConstraint.activate([
                header.topAnchor.constraint(equalTo: body.topAnchor, constant: 14),
                header.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 24),
                header.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -16),
                content.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
                content.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: inset),
                content.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -inset),
                content.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -20)
            ])
        }
        child?.didMove(toParent: self)
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let source, source.window != nil else { return }
        let rect = source.convert(source.bounds, to: view)
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let dx = rect.midX - safe.midX
        let dy = rect.midY - safe.midY
        var x = dx, y = dy
        if abs(dx) / max(1, safe.width) > abs(dy) / max(1, safe.height) {
            x += (dx < 0 ? 1 : -1) * ((panel.bounds.width + rect.width) / 2 + 10)
        } else {
            y += (dy < 0 ? 1 : -1) * ((panel.bounds.height + rect.height) / 2 + 10)
        }
        if horizontal?.constant != x { horizontal?.constant = x }
        if vertical?.constant != y { vertical?.constant = y }
    }

    fileprivate func requestClose() {
        guard !isModalInPresentation else { return }
        dismiss(animated: true)
    }

    public override func accessibilityPerformEscape() -> Bool {
        requestClose()
        return true
    }

    public override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))]
    }

    @objc private func escape() {
        if !SFDesignTokens.endTextEditing(in: view) { requestClose() }
    }
}

public struct SFDialogAction {
    fileprivate let title: String
    fileprivate let style: UIAlertAction.Style
    /// Opt in only for reversible, non-destructive single actions.
    fileprivate let allowsCommandReturn: Bool
    fileprivate let handler: ((SFDialogAction) -> Void)?

    public init(title: String, style: UIAlertAction.Style, allowsCommandReturn: Bool = false, handler: ((SFDialogAction) -> Void)? = nil) {
        self.title = title
        self.style = style
        self.allowsCommandReturn = allowsCommandReturn
        self.handler = handler
    }
}

/// App-owned prompts use the same panel as feature screens. Run callbacks only
/// after dismissal, so a selection can immediately present the next controller.
@MainActor
public final class SFGlassDialog: SFGlassPanelController {
    public private(set) var textFields: [UITextField]?
    private let stack = UIStackView()
    private var actions: [SFDialogAction] = []
    private var finishing = false
    private let isList: Bool

    public init(title: String, message: String?, preferredStyle: UIAlertController.Style) {
        isList = preferredStyle == .actionSheet
        super.init(title: title, content: stack, width: isList ? 490 : 440)
        stack.axis = .vertical
        stack.spacing = 10
        if let message, !message.isEmpty {
            let label = UILabel()
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .secondaryLabel
            label.numberOfLines = 0
            label.text = message
            stack.addArrangedSubview(label)
            stack.setCustomSpacing(18, after: label)
        }
    }

    public func addTextField(configurationHandler: (UITextField) -> Void) {
        let field = UITextField()
        SFDesignTokens.styleInput(field)
        configurationHandler(field)
        field.accessibilityLabel = field.placeholder ?? title
        field.backgroundColor = SFDesignTokens.surfaceElevated
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        field.addAction(UIAction { [weak self, weak field] _ in
            guard let fields = self?.textFields, let field,
                  let index = fields.firstIndex(of: field) else { return }
            if index + 1 < fields.count { fields[index + 1].becomeFirstResponder() }
            else { field.resignFirstResponder() }
        }, for: .editingDidEndOnExit)
        if textFields == nil { textFields = [] }
        textFields?.append(field)
        stack.addArrangedSubview(field)
    }

    public func addAction(_ action: SFDialogAction) {
        actions.append(action)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        let row = SFAdaptiveActionStack()
        row.minimumHorizontalWidth = 300
        row.distribution = .fillEqually
        row.spacing = 10
        let paired = !isList && actions.count == 2 && actions.allSatisfy { $0.title.count <= 6 }
        let optionIndices = actions.indices.filter { actions[$0].style != .cancel }
        let cancelIndices = actions.indices.filter { actions[$0].style == .cancel }

        func makeButton(for index: Int, inCard: Bool) -> UIButton {
            let item = actions[index]
            let primary = !isList && index == actions.firstIndex(where: { $0.style == .default })
            let role: SFDesignTokens.ActionRole = item.style == .destructive ? .destructive : (primary ? .primary : .secondary)
            var config = SFDesignTokens.actionConfiguration(item.title, role: role)
            config.contentInsets = .init(top: 12, leading: 16, bottom: 12, trailing: 16)
            if inCard { config.baseBackgroundColor = .clear }
            let button = SFDesignTokens.button(configuration: config)
            button.accessibilityLabel = item.title
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            if isList && item.style != .cancel { button.contentHorizontalAlignment = .leading }
            button.configurationUpdateHandler = { btn in btn.alpha = btn.isHighlighted ? 0.55 : 1 }
            button.addAction(UIAction { [weak self] _ in self?.finish(index) }, for: .touchUpInside)
            return button
        }

        if paired {
            for index in actions.indices {
                row.addArrangedSubview(makeButton(for: index, inCard: false))
            }
            stack.addArrangedSubview(row)
        } else if isList && optionIndices.count >= 2 {
            let grouped = SFGlassComponents.card(
                optionIndices.map { makeButton(for: $0, inCard: true) },
                separatorLeading: 16,
                displayScale: view.traitCollection.displayScale
            )
            stack.addArrangedSubview(grouped)
            for index in cancelIndices {
                stack.addArrangedSubview(makeButton(for: index, inCard: false))
            }
        } else {
            for index in (optionIndices + cancelIndices) {
                stack.addArrangedSubview(makeButton(for: index, inCard: false))
            }
        }
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        textFields?.first?.becomeFirstResponder()
    }

    private var keyboardAction: Int? {
        let options = actions.indices.filter { actions[$0].style != .cancel }
        guard !isList, options.count == 1, let index = options.first,
              actions[index].style == .default, actions[index].allowsCommandReturn else { return nil }
        return index
    }

    public override var keyCommands: [UIKeyCommand]? {
        var result = super.keyCommands ?? []
        if let index = keyboardAction {
            let command = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(confirmFromKeyboard))
            command.discoverabilityTitle = actions[index].title
            result.append(command)
        }
        return result
    }

    @objc private func confirmFromKeyboard() {
        if let index = keyboardAction { finish(index) }
    }

    fileprivate override func requestClose() {
        finish(actions.firstIndex { $0.style == .cancel })
    }

    private func finish(_ index: Int?) {
        guard !finishing else { return }
        finishing = true
        let selected = index.map { actions[$0] }
        actions.removeAll()
        view.endEditing(true)
        dismiss(animated: true) { [self] in
            withExtendedLifetime(self) {
                if let selected { selected.handler?(selected) }
            }
        }
    }
}
