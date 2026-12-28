import UIKit
import SFUIKitDesign

/// Pure-UIKit settings form for configuring the private Modal cloud Python endpoint and Proxy Auth credentials.
public final class SFModalPythonSettingsViewController: UIViewController {
    public var onSaved: (() -> Void)?
    public var onConfigChanged: (() -> Void)?

    private let config: SFModalPythonConfig
    private let executor: SFModalPythonExecutor

    private let endpointField = UITextField()
    private let keyField = UITextField()
    private let secretField = UITextField()
    private let toggleSecretButton = SFDesignTokens.button()
    private let statusLabel = UILabel()
    private let testButton = SFDesignTokens.button()
    private let clearButton = SFDesignTokens.button()
    private let saveButton = SFDesignTokens.button()
    private var connectionTest: Task<Void, Never>?

    deinit { connectionTest?.cancel() }

    public var isInline = false

    public init(config: SFModalPythonConfig = .shared, executor: SFModalPythonExecutor? = nil) {
        self.config = config
        self.executor = executor ?? SFModalPythonExecutor(config: config)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    /// Wraps this controller in a `.formSheet` navigation controller ready to present from settings or floating windows.
    public func makeFormSheetNavigationController() -> UINavigationController {
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)),
            style: .plain,
            target: self,
            action: #selector(handleClose)
        )
        let nav = UINavigationController(rootViewController: self)
        nav.modalPresentationStyle = .formSheet
        nav.preferredContentSize = CGSize(width: 540, height: 480)
        return nav
    }

    public override var keyCommands: [UIKeyCommand]? {
        isInline ? nil : [SFGlassComponents.escapeKeyCommand(action: #selector(handleClose))]
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "Python 云端引擎（Modal）"
        SFDesignTokens.styleForm(view)

        let endpointHeading = SFGlassComponents.label("Endpoint URL", .subheadline, weight: .semibold)
        configureCredentialField(
            endpointField,
            placeholder: "https://...modal.run",
            accessibilityLabel: "Modal Endpoint URL",
            keyboardType: .URL
        )
        endpointField.text = config.endpointURLString

        let keyHeading = SFGlassComponents.label("Modal-Key", .subheadline, weight: .semibold)
        configureCredentialField(
            keyField,
            placeholder: "wk-...",
            accessibilityLabel: "Modal-Key",
            keyboardType: .asciiCapable
        )
        keyField.text = config.modalKey
        keyField.isSecureTextEntry = true

        let secretHeading = SFGlassComponents.label("Modal-Secret", .subheadline, weight: .semibold)
        configureCredentialField(
            secretField,
            placeholder: "ws-...",
            accessibilityLabel: "Modal-Secret",
            keyboardType: .asciiCapable
        )
        secretField.isSecureTextEntry = true
        secretField.text = config.modalSecret
        configureSecretToggle()

        let formCard = SFGlassComponents.card([
            SFGlassComponents.padded(SFGlassComponents.vertical([endpointHeading, endpointField], gap: 6), top: 12, bottom: 12),
            SFGlassComponents.padded(SFGlassComponents.vertical([keyHeading, keyField], gap: 6), top: 12, bottom: 12),
            SFGlassComponents.padded(SFGlassComponents.vertical([secretHeading, secretField], gap: 6), top: 12, bottom: 12)
        ], separatorLeading: 16, displayScale: traitCollection.displayScale)

        let hintLabel = SFGlassComponents.label(
            "凭据加密存储在系统 Keychain 中，仅在切换为云端 Modal 模式时发送代码。",
            .footnote,
            color: .secondaryLabel
        )

        SFGlassComponents.style(statusLabel, .footnote, color: .secondaryLabel)
        statusLabel.accessibilityIdentifier = "modal.settings.status"
        statusLabel.text = config.isConfigured ? "已配置凭据，可点击「测试连接」验证延迟。" : "尚未完成配置，默认继续使用离线 CPython 模式。"

        configureActionButton(testButton, title: "测试连接", background: SFDesignTokens.subtleFill, foreground: .label)
        testButton.addAction(UIAction { [weak self] _ in self?.runConnectionTest() }, for: .touchUpInside)

        configureActionButton(clearButton, title: "清除凭据", background: UIColor.systemRed.withAlphaComponent(0.12), foreground: .systemRed)
        clearButton.addAction(UIAction { [weak self] _ in self?.clearCredentials() }, for: .touchUpInside)

        configureActionButton(saveButton, title: "保存", background: SFDesignTokens.actionFill, foreground: SFDesignTokens.onActionFill)
        saveButton.addAction(UIAction { [weak self] _ in self?.saveConfiguration() }, for: .touchUpInside)

        let actions = SFAdaptiveActionStack(arrangedSubviews: [testButton, clearButton, saveButton])
        actions.minimumHorizontalWidth = 340
        actions.spacing = 10
        actions.distribution = .fillEqually

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = SFGlassComponents.vertical([
            SFDesignTokens.sectionLabel("Modal 服务与 Proxy Token"),
            formCard,
            hintLabel,
            statusLabel,
            actions
        ], gap: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
    }

    private func configureCredentialField(
        _ field: UITextField,
        placeholder: String,
        accessibilityLabel: String,
        keyboardType: UIKeyboardType
    ) {
        SFDesignTokens.styleInput(field)
        field.placeholder = placeholder
        field.accessibilityLabel = accessibilityLabel
        field.keyboardType = keyboardType
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.spellCheckingType = .no
        field.clearButtonMode = .whileEditing
        field.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        field.addAction(UIAction { [weak self] _ in
            self?.cancelTest()
            self?.setStatus("配置已更改，请重新测试连接。", color: .secondaryLabel)
        }, for: .editingChanged)
    }

    private func configureSecretToggle() {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: "eye", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        cfg.baseForegroundColor = .secondaryLabel
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 10)
        toggleSecretButton.configuration = cfg
        toggleSecretButton.accessibilityLabel = "显示或隐藏 Modal-Secret"
        SFDesignTokens.applyNoPlatterHover(to: toggleSecretButton)
        toggleSecretButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.secretField.isSecureTextEntry.toggle()
            let symbol = self.secretField.isSecureTextEntry ? "eye" : "eye.slash"
            var next = self.toggleSecretButton.configuration
            next?.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
            self.toggleSecretButton.configuration = next
        }, for: .touchUpInside)
        toggleSecretButton.sizeToFit()
        secretField.rightView = toggleSecretButton
        secretField.rightViewMode = .always
        secretField.clearButtonMode = .never
    }

    private func configureActionButton(_ button: UIButton, title: String, background: UIColor, foreground: UIColor) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.baseBackgroundColor = background
        cfg.baseForegroundColor = foreground
        cfg.cornerStyle = .capsule
        cfg.buttonSize = .medium
        button.configuration = cfg
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        SFDesignTokens.applyNoPlatterHover(to: button)
    }

    private func setStatus(_ text: String, color: UIColor) {
        statusLabel.text = text
        statusLabel.textColor = color
    }

    private func cancelTest() {
        connectionTest?.cancel()
        connectionTest = nil
        testButton.isEnabled = true
    }

    private func runConnectionTest() {
        guard connectionTest == nil else { return }
        let endpoint = endpointField.text ?? ""
        let key = keyField.text ?? ""
        let secret = secretField.text ?? ""
        testButton.isEnabled = false
        setStatus("正在测试连接…", color: .secondaryLabel)
        connectionTest = executor.testConnection(endpoint: endpoint, key: key, secret: secret) { [weak self] result in
            guard let self else { return }
            self.connectionTest = nil
            self.testButton.isEnabled = true
            switch result {
            case .success(let ms):
                self.setStatus("连接成功 · \(ms) ms", color: .systemGreen)
            case .failure(let error):
                self.setStatus(error.localizedDescription, color: .systemRed)
            }
        }
    }

    private func clearCredentials() {
        cancelTest()
        let cleared = config.clearCredentials(clearEndpoint: false)
        keyField.text = ""
        secretField.text = ""
        if cleared {
            setStatus("已清除 Keychain 凭据并切回离线 CPython 模式。", color: .secondaryLabel)
        } else {
            setStatus("已切回离线模式，部分 Keychain 凭据清除失败，请重试。", color: .systemRed)
        }
        onConfigChanged?()
    }

    private func saveConfiguration() {
        cancelTest()
        let endpoint = (endpointField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = (keyField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = (secretField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard SFModalPythonConfig.validatedEndpointURL(endpoint) != nil else {
            setStatus("请输入有效的 HTTPS 地址（例如 https://...modal.run）", color: .systemRed)
            return
        }
        guard SFModalPythonConfig.validToken(key), SFModalPythonConfig.validToken(secret) else {
            setStatus("请检查 Modal-Key 和 Modal-Secret，不能包含空格或控制字符", color: .systemRed)
            return
        }
        guard config.saveConfiguration(endpoint: endpoint, key: key, secret: secret) else {
            setStatus("写入系统 Keychain 失败，请稍后重试", color: .systemRed)
            return
        }
        onConfigChanged?()
        onSaved?()
        if isInline {
            setStatus("已保存", color: .label)
            view.endEditing(true)
        } else {
            dismiss(animated: true)
        }
    }

    @objc private func handleClose() {
        cancelTest()
        if isInline { view.endEditing(true) } else { dismiss(animated: true) }
    }
}
