import UIKit
import WebKit
import SFUIKitDesign

final class SFBrowserSettingsPopoverController: UIViewController, UIPopoverPresentationControllerDelegate {
    private let settings: SFBrowserSettingsStore
    private let host: String?
    private let stack = UIStackView()
    private let percent = SFDesignTokens.button()
    private let mode = UISegmentedControl(items: ["桌面版", "移动版"])
    private let shortcuts = UISegmentedControl(items: ["75%", "85%", "100%", "125%"])
    private let sites = UIStackView()
    private let smaller = SFDesignTokens.button()
    private let larger = SFDesignTokens.button()
    private let status = UILabel()
    private let makeDefault = SFDesignTokens.button()
    private let presets = [0.75, 0.85, 1, 1.25]
    var clearHistory: (() -> Void)?

    init(host: String?, settings: SFBrowserSettingsStore, anchor: UIView) {
        self.host = host
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .popover
        preferredContentSize = CGSize(width: 310, height: 480)
        popoverPresentationController?.sourceView = anchor
        popoverPresentationController?.sourceRect = anchor.bounds
        popoverPresentationController?.delegate = self
    }

    required init?(coder: NSCoder) { nil }
    func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle { .none }

    private func label(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .label
        label.lineBreakMode = .byTruncatingMiddle
        return label
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> UIButton {
        let button = SFDesignTokens.button()
        button.setTitle(title, for: .normal)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func row(_ views: [UIView]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views)
        row.alignment = .center
        row.spacing = 8
        return row
    }

    private func separator() {
        let line = UIView()
        line.backgroundColor = .separator
        line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        stack.addArrangedSubview(line)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        _ = SFDesignTokens.addGlass(to: view, shape: .rounded(18))
        let scroll = UIScrollView(frame: view.bounds)
        scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scroll)
        scroll.addSubview(stack)
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let guide = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
        stack.addArrangedSubview(label(host ?? "所有网页 · 默认大小"))
        let stepper = row([smaller, percent, larger])
        stepper.distribution = .fillEqually
        smaller.setTitle("A−", for: .normal)
        larger.setTitle("A+", for: .normal)
        percent.accessibilityHint = "还原到 100%"
        for (button, delta) in [(smaller, -1), (percent, 0), (larger, 1)] {
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let stops = SFBrowserSettingsStore.stops
                guard let index = stops.firstIndex(of: self.settings.effectiveZoom(for: self.host)),
                      stops.indices.contains(index + delta) else { return }
                self.settings.setZoom(delta == 0 ? 1 : stops[index + delta], for: self.host)
                self.refresh()
            }, for: .touchUpInside)
        }
        stack.addArrangedSubview(stepper)
        shortcuts.addAction(UIAction { [weak self] _ in
            guard let self, self.presets.indices.contains(self.shortcuts.selectedSegmentIndex) else { return }
            self.settings.setZoom(self.presets[self.shortcuts.selectedSegmentIndex], for: self.host)
            self.refresh()
        }, for: .valueChanged)
        stack.addArrangedSubview(shortcuts)
        makeDefault.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.settings.setZoom(self.settings.effectiveZoom(for: self.host), for: nil)
            self.refresh()
        }, for: .touchUpInside)
        makeDefault.isHidden = host == nil
        stack.addArrangedSubview(makeDefault)
        separator()
        mode.isEnabled = host != nil
        mode.addAction(UIAction { [weak self] _ in
            guard let self, let host = self.host else { return }
            self.settings.setContentMode(self.mode.selectedSegmentIndex == 0 ? .desktop : .mobile, for: host)
            self.refresh()
        }, for: .valueChanged)
        stack.addArrangedSubview(mode)
        let toggle = UISwitch()
        toggle.isOn = settings.copySnapshotToClipboard
        toggle.accessibilityLabel = "截图同时复制到剪贴板"
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            self?.settings.copySnapshotToClipboard = toggle?.isOn == true
        }, for: .valueChanged)
        stack.addArrangedSubview(row([label("截图同时复制到剪贴板"), toggle]))
        separator()
        let cache = button("清除本站缓存") { [weak self] in self?.clearCache() }
        cache.isEnabled = host != nil
        let history = button("清空历史") { [weak self] in
            guard let self else { return }
            self.dismiss(animated: true, completion: self.clearHistory)
        }
        stack.addArrangedSubview(row([cache, UIView(), history]))
        status.font = .preferredFont(forTextStyle: .caption1)
        status.textColor = .secondaryLabel
        status.numberOfLines = 0
        status.isHidden = true
        stack.addArrangedSubview(status)
        separator()
        let reset = button("全部重置") { [weak self] in
            guard let self else { return }
            let alert = SFGlassDialog(title: "重置网页偏好？", message: "清除所有站点的缩放和版式，默认大小恢复为 100%。", preferredStyle: .alert)
            alert.addAction(SFDialogAction(title: "取消", style: .cancel))
            alert.addAction(SFDialogAction(title: "重置", style: .destructive) { [weak self] _ in
                self?.settings.resetSites()
                self?.refresh()
            })
            self.present(alert, animated: true)
        }
        stack.addArrangedSubview(row([label("独立站点偏好"), reset]))
        sites.axis = .vertical
        stack.addArrangedSubview(sites)
        refresh()
    }

    private func refresh() {
        let zoom = settings.effectiveZoom(for: host)
        percent.setTitle("\(Int((zoom * 100).rounded()))%", for: .normal)
        smaller.isEnabled = zoom > 0.5
        larger.isEnabled = zoom < 1.5
        shortcuts.selectedSegmentIndex = presets.firstIndex(of: zoom) ?? UISegmentedControl.noSegment
        mode.selectedSegmentIndex = settings.effectiveContentMode(for: host) == .desktop ? 0 : 1
        makeDefault.setTitle("设为全部默认（当前 \(Int((settings.defaultPageZoom * 100).rounded()))%）", for: .normal)
        sites.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for name in settings.hosts.reversed() {
            let clear = button("清除") { [weak self] in
                self?.settings.clear(name)
                self?.refresh()
            }
            clear.setContentCompressionResistancePriority(.required, for: .horizontal)
            clear.accessibilityLabel = "清除 \(name) 的偏好"
            sites.addArrangedSubview(row([label(name), clear]))
        }
        if settings.hosts.isEmpty { sites.addArrangedSubview(label("暂无独立设置")) }
    }

    private func clearCache() {
        guard let host else { return }
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        let data = WKWebsiteDataStore.default()
        data.fetchDataRecords(ofTypes: types) { [weak self] records in
            let matches = records.filter { $0.displayName.lowercased() == host }
            guard !matches.isEmpty else {
                self?.status.text = "未找到可单独清理的本站缓存"
                self?.status.isHidden = false
                return
            }
            data.removeData(ofTypes: types, for: matches) {
                self?.status.text = "已清除缓存，保留登录状态"
                self?.status.isHidden = false
            }
        }
    }
}
