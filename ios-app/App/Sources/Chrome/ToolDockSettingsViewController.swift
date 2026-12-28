import UIKit
import SFModel
import SFUIKitDesign

final class ToolDockSettingsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    var isInline = false
    private var config = SFDockPreferences.layoutConfig()
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let colors = UISwitch()

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var keyCommands: [UIKeyCommand]? {
        isInline ? nil : [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close))]
    }

    @objc private func close() { if !isInline { dismiss(animated: true) } }
    override func accessibilityPerformEscape() -> Bool {
        guard !isInline else { return false }
        close()
        return true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        let shade = UIControl(frame: view.bounds)
        shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        shade.addTarget(self, action: #selector(close), for: .touchUpInside)
        view.addSubview(shade)
        let panel = SFGlassPanelView()
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        func caption(_ text: String, _ style: UIFont.TextStyle) -> UILabel {
            let label = UILabel()
            label.text = text
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: style)
            label.adjustsFontForContentSizeCategory = true
            return label
        }
        let heading = caption("工具坞设置", .title2)
        heading.font = .boldSystemFont(ofSize: heading.font.pointSize)
        let cancel = SFDesignTokens.button(type: .close)
        cancel.addTarget(self, action: #selector(close), for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [heading, cancel])
        header.alignment = .center
        let hint = caption("点击眼睛隐藏或恢复 · 拖动排序与跨页分配", .footnote)
        hint.textColor = .secondaryLabel
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.isEditing = true
        table.estimatedRowHeight = 60
        colors.isOn = SFDockPreferences.hideInkColors()
        colors.accessibilityLabel = "隐藏主页画笔颜色点"
        colors.addAction(UIAction { [weak self] _ in
            if let self { SFDockPreferences.setHideInkColors(self.colors.isOn) }
        }, for: .valueChanged)
        let option = UIStackView(arrangedSubviews: [caption("隐藏主页画笔颜色点", .body), colors])
        option.alignment = .center
        let reset = SFDesignTokens.button()
        reset.setTitle("恢复默认顺序与显示", for: .normal)
        reset.setTitleColor(.systemRed, for: .normal)
        reset.titleLabel?.numberOfLines = 0
        reset.addAction(UIAction { [weak self] _ in
            SFDockPreferences.resetLayoutConfig()
            SFDockPreferences.setHideInkColors(false)
            self?.colors.isOn = false
        }, for: .touchUpInside)
        let done = SFDesignTokens.button()
        done.setTitle("完成", for: .normal)
        done.backgroundColor = SFDesignTokens.actionFill
        done.setTitleColor(SFDesignTokens.onActionFill, for: .normal)
        done.layer.cornerRadius = 12
        done.addTarget(self, action: #selector(close), for: .touchUpInside)
        let footer = UIStackView(arrangedSubviews: [reset, UIView(), done])
        let body = UIStackView(arrangedSubviews: [header, hint, table, option, footer])
        body.axis = .vertical
        body.spacing = 8
        body.translatesAutoresizingMaskIntoConstraints = false
        if isInline {
            view.accessibilityViewIsModal = false
            shade.removeFromSuperview()
            panel.removeFromSuperview()
            [header, option, done].forEach { $0.removeFromSuperview() }
            view.addSubview(body)
            NSLayoutConstraint.activate([
                body.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                body.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                body.topAnchor.constraint(equalTo: view.topAnchor),
                body.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                reset.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            ])
            NotificationCenter.default.addObserver(self, selector: #selector(syncLayout), name: .sfDockLayoutDidChange, object: nil)
            return
        }
        panel.contentView.addSubview(body)
        let safe = view.safeAreaLayoutGuide
        let width = panel.widthAnchor.constraint(equalToConstant: 560)
        let height = panel.heightAnchor.constraint(equalToConstant: 680)
        width.priority = .defaultHigh
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width, height, panel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
            panel.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, constant: -24),
            body.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 16),
            body.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -16),
            body.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 16),
            body.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -16),
            done.widthAnchor.constraint(equalToConstant: 84), done.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(syncLayout), name: .sfDockLayoutDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(syncColors), name: .sfDockInkColorsVisibilityDidChange, object: nil)
    }

    @objc private func syncColors() { colors.isOn = SFDockPreferences.hideInkColors() }

    @objc private func syncLayout() {
        let next = SFDockPreferences.layoutConfig()
        guard next != config else { return }
        config = next
        table.reloadData()
    }

    func numberOfSections(in tableView: UITableView) -> Int { 3 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { config.items(section).count }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["主页（第一页）", "右滑页（第二页）", "隐藏的工具"][section]
    }
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 1 { return "工具坞设置 · 固定在右滑页最右侧" }
        if section == 2 && config.hiddenItems.isEmpty { return "暂无隐藏的工具 · 点击上方工具右侧的眼睛图标即可移入此处" }
        return nil
    }

    func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
    func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }
    func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { true }

    private var lastVisible: Bool { config.primaryItems.count + config.secondaryItems.count == 1 }

    func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath,
                   toProposedIndexPath target: IndexPath) -> IndexPath {
        source.section != 2 && target.section == 2 && lastVisible ? source : target
    }

    func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to target: IndexPath) {
        let id = config.items(source.section)[source.row]
        if config.move(id, to: target.section, at: target.row) { SFDockPreferences.saveLayoutConfig(config) }
        DispatchQueue.main.async { [weak self] in self?.table.reloadData() }
    }

    private func transfer(_ id: SFDockItemID, to section: Int) -> Bool {
        guard let page = (0...2).first(where: { config.items($0).contains(id) }),
              let row = config.items(page).firstIndex(of: id), page != section,
              config.move(id, to: section) else { return false }
        SFDockPreferences.saveLayoutConfig(config)
        table.performBatchUpdates {
            table.moveRow(at: IndexPath(row: row, section: page),
                          to: IndexPath(row: config.items(section).count - 1, section: section))
        } completion: { [weak self] _ in self?.table.reloadData() }
        return true
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let id = config.items(path.section)[path.row]
        let hidden = path.section == 2
        let destination = hidden ? config.hiddenItems[path.row].originPage : 2
        let tools: [SFDockItemID: SFToolType] = [.pen: .pen, .pencil: .pencil, .highlighter: .highlighter,
            .eraser: .eraser, .lasso: .lasso, .laser: .laser, .pointer: .pointer, .hand: .hand, .text: .text]
        let symbols: [SFDockItemID: String] = [.undo: "arrow.uturn.backward", .redo: "arrow.uturn.forward",
            .geometry: "triangle", .paperSettings: "slider.horizontal.3"]
        var info = cell.defaultContentConfiguration()
        info.text = id.title
        info.textProperties.numberOfLines = 0
        info.image = UIImage(systemName: tools[id]?.sfSymbolName ?? symbols[id] ?? "pencil")
        if hidden {
            info.secondaryText = destination == 0 ? "原属主页" : "原属右滑"
            info.textProperties.color = UIColor.label.withAlphaComponent(0.6)
            info.imageProperties.tintColor = .secondaryLabel
        }
        cell.contentConfiguration = info
        let controls = UIStackView()
        controls.spacing = 4
        var actions: [UIAccessibilityCustomAction] = []
        func add(_ button: UIButton, _ title: String, _ page: Int, width: CGFloat) {
            button.accessibilityLabel = title + id.title
            button.addAction(UIAction { [weak self] _ in _ = self?.transfer(id, to: page) }, for: .touchUpInside)
            controls.addArrangedSubview(button)
            button.widthAnchor.constraint(equalToConstant: width).isActive = true
            if button.isEnabled {
                actions.append(UIAccessibilityCustomAction(name: title) { [weak self] _ in self?.transfer(id, to: page) ?? false })
            }
        }
        if !hidden {
            let cross = SFDesignTokens.button()
            cross.setTitle(path.section == 0 ? "→右滑" : "←主页", for: .normal)
            cross.setTitleColor(SFDesignTokens.brandText, for: .normal)
            cross.titleLabel?.font = .systemFont(ofSize: 14)
            add(cross, path.section == 0 ? "移到右滑页" : "移到主页", 1 - path.section, width: 54)
        }
        let eye = SFDesignTokens.floatingButton()
        eye.setImage(UIImage(systemName: hidden ? "eye.slash" : "eye"), for: .normal)
        eye.tintColor = hidden ? .secondaryLabel : SFDesignTokens.brandAccent
        eye.backgroundColor = eye.tintColor.withAlphaComponent(0.12)
        eye.layer.cornerRadius = 14
        eye.isEnabled = hidden || !lastVisible
        SFDesignTokens.applyIconInteraction(to: eye, tooltip: hidden ? "恢复" : "隐藏")
        add(eye, hidden ? "恢复" : "隐藏", destination, width: 44)
        controls.frame = CGRect(x: 0, y: 0, width: hidden ? 44 : 102, height: 44)
        cell.editingAccessoryView = controls
        cell.accessibilityCustomActions = actions
        return cell
    }
}
