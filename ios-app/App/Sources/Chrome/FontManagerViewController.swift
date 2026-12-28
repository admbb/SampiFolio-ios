import UIKit
import SFUIKitDesign

private final class FontPaper: UIView {
    override func draw(_ rect: CGRect) {
        let path = UIBezierPath()
        for x in stride(from: CGFloat(0), through: bounds.width, by: 16) {
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
        }
        for y in stride(from: CGFloat(0), through: bounds.height, by: 16) {
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: bounds.width, y: y))
        }
        UIColor.systemBlue.withAlphaComponent(0.16).setStroke()
        path.lineWidth = 0.6
        path.stroke()
    }
}

final class FontManagerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    var isInline = false
    private let store = SFFontCatalogStore.shared
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let sample = UITextField()
    private let paper = FontPaper()
    private let size = UISlider()
    private let status = UILabel()
    private let dark = UISwitch()
    private let clean = SFDesignTokens.button()
    private var selected = SFFontCatalogStore.groups[0][0]

    func makeFormSheetNavigationController() -> UINavigationController {
        let nav = UINavigationController(rootViewController: self)
        nav.modalPresentationStyle = .formSheet
        nav.preferredContentSize = CGSize(width: 600, height: 740)
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "笔记字体"
        let download = UIAction(title: "下载推荐手写组") { [weak self] _ in
            for item in SFFontCatalogStore.groups.flatMap({ $0 }) where ["手札体", "楷体", "Patrick Hand"].contains(item.displayName) {
                self?.store.download(item)
            }
        }
        if !isInline {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: download.title, primaryAction: download)
        }
        view.backgroundColor = isInline ? .clear : .systemGroupedBackground
        selected = store.ready.first { $0.id == store.defaultFontPostScriptName } ?? selected
        sample.text = "例题 01  求证 a² + b² ≥ 2ab"
        sample.returnKeyType = .done
        sample.addAction(UIAction { [weak self] _ in self?.sample.resignFirstResponder() }, for: .editingDidEndOnExit)
        sample.adjustsFontSizeToFitWidth = true
        paper.contentMode = .redraw
        paper.layer.cornerRadius = 12
        paper.clipsToBounds = true
        paper.addSubview(sample)
        sample.translatesAutoresizingMaskIntoConstraints = false
        status.font = .preferredFont(forTextStyle: .caption1)
        status.adjustsFontSizeToFitWidth = true
        size.minimumValue = 14
        size.maximumValue = 24
        size.value = 20
        size.accessibilityLabel = "预览字号"
        let label = UILabel()
        label.text = "深色纸"
        label.font = .preferredFont(forTextStyle: .footnote)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        let controls = UIStackView(arrangedSubviews: [size, label, dark])
        controls.spacing = 12
        for control in [size as UIControl, dark] {
            control.addAction(UIAction { [weak self] _ in self?.preview() }, for: .valueChanged)
        }
        let stack = UIStackView(arrangedSubviews: [status, paper, controls, table, clean])
        if isInline {
            var config = UIButton.Configuration.gray()
            config.cornerStyle = .capsule
            config.title = download.title
            config.titleLineBreakMode = .byWordWrapping
            let button = SFDesignTokens.button(configuration: config, primaryAction: download)
            button.accessibilityLabel = download.title
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            clean.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            stack.insertArrangedSubview(button, at: 0)
        }
        stack.axis = .vertical
        stack.spacing = 7
        view.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: safe.topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: isInline ? 0 : 12),
            stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: isInline ? 0 : -12),
            stack.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            paper.heightAnchor.constraint(equalToConstant: 56),
            sample.leadingAnchor.constraint(equalTo: paper.leadingAnchor, constant: 12),
            sample.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -12),
            sample.centerYAnchor.constraint(equalTo: paper.centerYAnchor)
        ])
        table.dataSource = self
        table.delegate = self
        table.keyboardDismissMode = .onDrag
        clean.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let alert = SFGlassDialog(title: "清理开源字体？", message: "使用这些字体的笔记将暂时以苹方显示。", preferredStyle: .alert)
            alert.addAction(SFDialogAction(title: "取消", style: .cancel))
            alert.addAction(SFDialogAction(title: "清理", style: .destructive) { [weak self] _ in
                for item in SFFontCatalogStore.groups[2] { self?.store.remove(item) }
            })
            self.present(alert, animated: true)
        }, for: .touchUpInside)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .sfFontCatalogDidChange, object: nil)
        refresh()
    }

    @objc private func refresh() {
        preview()
        clean.isEnabled = store.bytes > 0
        clean.setTitle("清理已下载开源字体 · " + ByteCountFormatter.string(fromByteCount: Int64(store.bytes), countStyle: .file), for: .normal)
        table.reloadData()
    }

    private func preview() {
        paper.backgroundColor = dark.isOn ? .black : .white
        sample.textColor = dark.isOn ? .white : .black
        sample.font = SFFontCatalogStore.resolveFont(postScriptName: selected.id, size: CGFloat(size.value))
        let state: String
        switch store.state(selected) {
        case .installed: state = "已就绪"
        case .available: state = "未下载 · 替代预览"
        case .downloading: state = "下载中"
        case .failed: state = "下载失败"
        }
        status.text = store.removalError ?? "\(selected.displayName) · \(selected.id) · \(Int(size.value)) pt · \(state)"
    }

    func numberOfSections(in tableView: UITableView) -> Int { 3 }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["系统内置", "Apple 手写与书卷字体", "开源精选 · SIL OFL 1.1"][section]
    }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        SFFontCatalogStore.groups[section].count
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        selected = SFFontCatalogStore.groups[indexPath.section][indexPath.row]
        table.deselectRow(at: indexPath, animated: true)
        preview()
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let item = SFFontCatalogStore.groups[indexPath.section][indexPath.row]
        cell.textLabel?.text = item.displayName
        cell.textLabel?.adjustsFontSizeToFitWidth = true
        cell.detailTextLabel?.numberOfLines = 0
        cell.detailTextLabel?.text = item.sampleText
        cell.detailTextLabel?.font = SFFontCatalogStore.resolveFont(postScriptName: item.id, size: 15)
        let actions = UIStackView()
        actions.spacing = 10
        func button(_ text: String, action: @escaping () -> Void) -> UIButton {
            let b = SFDesignTokens.button()
            b.setTitle(text, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 14)
            b.addAction(UIAction { _ in action() }, for: .touchUpInside)
            actions.addArrangedSubview(b)
            return b
        }
        switch store.state(item) {
        case .installed:
            let active = store.defaultFontPostScriptName == item.id
            button(active ? "✓ 默认" : "设为默认") { [weak self] in
                self?.selected = item
                self?.store.defaultFontPostScriptName = item.id
            }.isEnabled = !active
            if item.removable {
                button("删除") { [weak self] in self?.store.remove(item) }.setTitleColor(.systemRed, for: .normal)
            }
        case .available, .failed:
            if case .failed(let error) = store.state(item) {
                cell.detailTextLabel?.text = error
                cell.detailTextLabel?.textColor = .systemRed
            }
            _ = button("下载") { [weak self] in self?.store.download(item) }
        case .downloading(let progress):
            let cancel = button("×") { [weak self] in self?.store.cancel(item) }
            cancel.accessibilityLabel = "取消下载 \(Int(progress * 100))%"
            cancel.widthAnchor.constraint(equalToConstant: 44).isActive = true
            cancel.heightAnchor.constraint(equalToConstant: 44).isActive = true
            let ring = CAShapeLayer()
            ring.path = UIBezierPath(arcCenter: CGPoint(x: 22, y: 22), radius: 16, startAngle: -.pi/2, endAngle: .pi*1.5, clockwise: true).cgPath
            ring.strokeEnd = CGFloat(max(0.03, progress))
            ring.lineWidth = 3
            ring.fillColor = UIColor.clear.cgColor
            ring.strokeColor = UIColor.systemBlue.cgColor
            cancel.layer.addSublayer(ring)
        }
        actions.frame.size = actions.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        cell.accessoryView = actions
        return cell
    }
}
