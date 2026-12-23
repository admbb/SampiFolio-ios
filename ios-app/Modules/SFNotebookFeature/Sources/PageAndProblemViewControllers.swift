import UIKit
import SFModel
import SFStorage
import SFNetwork
import SFUIKitDesign

/// Multi-page management sheet: switch, add, duplicate, bookmark, delete, and jump to page.
public final class PageManagerSheetViewController: UIViewController {
    public var pageCount: Int = 1
    public var currentPageIndex: Int = 0
    public var bookmarkedPages: Set<Int> = []

    public var onSelectPage: ((Int) -> Void)?
    public var onAddPage: (() -> Void)?
    public var onDuplicatePage: ((Int) -> Void)?
    public var onDeletePage: ((Int) -> Void)?
    public var onToggleBookmark: ((Int) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "页面管理（共 \(pageCount) 页）"
        view.backgroundColor = .systemGroupedBackground

        let addBtn = UIButton(type: .system)
        addBtn.setTitle("+ 新建空白页", for: .normal)
        addBtn.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        addBtn.backgroundColor = SFDesignTokens.accentBlue
        addBtn.setTitleColor(.white, for: .normal)
        addBtn.layer.cornerRadius = 12
        addBtn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        addBtn.addAction(UIAction { [weak self] _ in
            self?.onAddPage?()
            self?.dismiss(animated: true)
        }, for: .touchUpInside)

        let scroll = UIScrollView()
        let list = UIStackView()
        list.axis = .vertical
        list.spacing = 8
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(list)

        for idx in 0..<max(1, pageCount) {
            let row = UIStackView()
            row.spacing = 8
            row.alignment = .center

            let selectBtn = UIButton(type: .system)
            let mark = bookmarkedPages.contains(idx) ? " ★" : ""
            let cur = idx == currentPageIndex ? "（当前）" : ""
            selectBtn.setTitle("第 \(idx + 1) 页\(mark) \(cur)", for: .normal)
            selectBtn.contentHorizontalAlignment = .leading
            selectBtn.backgroundColor = idx == currentPageIndex ? SFDesignTokens.accentBlue.withAlphaComponent(0.16) : .secondarySystemGroupedBackground
            selectBtn.layer.cornerRadius = 10
            selectBtn.contentEdgeInsets = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
            selectBtn.addAction(UIAction { [weak self] _ in
                self?.onSelectPage?(idx)
                self?.dismiss(animated: true)
            }, for: .touchUpInside)

            let starBtn = UIButton(type: .system)
            starBtn.setImage(UIImage(systemName: bookmarkedPages.contains(idx) ? "star.fill" : "star"), for: .normal)
            starBtn.tintColor = .systemOrange
            starBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
            starBtn.addAction(UIAction { [weak self] _ in
                self?.onToggleBookmark?(idx)
                self?.dismiss(animated: true)
            }, for: .touchUpInside)

            let dupBtn = UIButton(type: .system)
            dupBtn.setImage(UIImage(systemName: "plus.square.on.square"), for: .normal)
            dupBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
            dupBtn.addAction(UIAction { [weak self] _ in
                self?.onDuplicatePage?(idx)
                self?.dismiss(animated: true)
            }, for: .touchUpInside)

            row.addArrangedSubview(selectBtn)
            row.addArrangedSubview(starBtn)
            row.addArrangedSubview(dupBtn)

            if pageCount > 1 {
                let delBtn = UIButton(type: .system)
                delBtn.setImage(UIImage(systemName: "trash"), for: .normal)
                delBtn.tintColor = .systemRed
                delBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
                delBtn.addAction(UIAction { [weak self] _ in
                    self?.onDeletePage?(idx)
                    self?.dismiss(animated: true)
                }, for: .touchUpInside)
                row.addArrangedSubview(delBtn)
            }
            list.addArrangedSubview(row)
        }

        let stack = UIStackView(arrangedSubviews: [addBtn, scroll])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            list.topAnchor.constraint(equalTo: scroll.topAnchor),
            list.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
    }
}

/// Problem bank / teaching stage / mistake book manager aligned with Android `ProblemBankDialog`.
public final class ProblemBankViewController: UIViewController {
    public var notebookId: String = "default-ipad-notebook"
    private let library = NotebookLibraryStore()
    private var problems: [SFProblemMeta] = []
    private var filterMistakeOnly = false
    private let listStack = UIStackView()
    public var currentPageIndex: Int = 0
    public var onJumpToPage: ((Int) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "题库与错题本"
        view.backgroundColor = .systemGroupedBackground
        problems = library.loadProblems(notebookId: notebookId)

        let filterSeg = UISegmentedControl(items: ["全部题目", "仅错题"])
        filterSeg.selectedSegmentIndex = 0
        filterSeg.addAction(UIAction { [weak self] _ in
            self?.filterMistakeOnly = filterSeg.selectedSegmentIndex == 1
            self?.reloadList()
        }, for: .valueChanged)

        let addBtn = UIButton(type: .system)
        addBtn.setTitle("+ 录入当前页为题目", for: .normal)
        addBtn.backgroundColor = SFDesignTokens.accentBlue
        addBtn.setTitleColor(.white, for: .normal)
        addBtn.layer.cornerRadius = 10
        addBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        addBtn.addAction(UIAction { [weak self] _ in self?.promptAddProblem() }, for: .touchUpInside)

        let scroll = UIScrollView()
        listStack.axis = .vertical
        listStack.spacing = 8
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(listStack)

        let outer = UIStackView(arrangedSubviews: [filterSeg, addBtn, scroll])
        outer.axis = .vertical
        outer.spacing = 12
        outer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outer)

        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            outer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            outer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            outer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            listStack.topAnchor.constraint(equalTo: scroll.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            listStack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
        reloadList()
    }

    private func reloadList() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let items = filterMistakeOnly ? problems.filter(\.isMistake) : problems
        if items.isEmpty {
            let empty = UILabel()
            empty.text = "暂无题目记录，点击上方按钮将当前页归档到题库。"
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            listStack.addArrangedSubview(empty)
            return
        }
        for item in items {
            let card = UIButton(type: .system)
            let stars = String(repeating: "★", count: item.difficulty)
            let flag = item.isMistake ? " [错题]" : ""
            card.setTitle("\(item.title)\(flag)\n\(item.stage.rawValue) · \(item.knowledgeTag) · \(stars) · 第\(item.pageIndex + 1)页", for: .normal)
            card.titleLabel?.numberOfLines = 2
            card.contentHorizontalAlignment = .leading
            card.backgroundColor = .secondarySystemGroupedBackground
            card.layer.cornerRadius = 10
            card.contentEdgeInsets = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
            card.addAction(UIAction { [weak self] _ in
                self?.onJumpToPage?(item.pageIndex)
                self?.dismiss(animated: true)
            }, for: .touchUpInside)
            card.menu = UIMenu(children: [
                UIAction(title: "编辑", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.editProblem(item) },
                UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.deleteProblem(item) }
            ])
            listStack.addArrangedSubview(card)
        }
    }

    private func promptAddProblem() {
        let alert = UIAlertController(title: "录入题目", message: "关联第 \(currentPageIndex + 1) 页", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "题目标题（如：含参单调性讨论）" }
        alert.addTextField { $0.placeholder = "知识点（如：导数 / 解析几何）" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存为普通题", style: .default) { [weak self] _ in
            self?.saveProblem(title: alert.textFields?[0].text ?? "未命名题目", tag: alert.textFields?[1].text ?? "数学", mistake: false)
        })
        alert.addAction(UIAlertAction(title: "标记为错题", style: .destructive) { [weak self] _ in
            self?.saveProblem(title: alert.textFields?[0].text ?? "未命名错题", tag: alert.textFields?[1].text ?? "易错", mistake: true)
        })
        present(alert, animated: true)
    }

    private func saveProblem(title: String, tag: String, mistake: Bool) {
        let meta = SFProblemMeta(title: title.isEmpty ? "未命名题目" : title, knowledgeTag: tag.isEmpty ? "数学" : tag, difficulty: 3, isMistake: mistake, stage: mistake ? .mistake : .example, pageIndex: currentPageIndex)
        problems.insert(meta, at: 0)
        library.saveProblems(problems, notebookId: notebookId)
        reloadList()
    }

    private func editProblem(_ item: SFProblemMeta) {
        let alert = UIAlertController(title: "编辑题目", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = item.title; $0.placeholder = "题目标题" }
        alert.addTextField { $0.text = item.knowledgeTag; $0.placeholder = "知识点" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            guard let self = self, let index = self.problems.firstIndex(where: { $0.id == item.id }) else { return }
            self.problems[index].title = alert.textFields?[0].text ?? item.title
            self.problems[index].knowledgeTag = alert.textFields?[1].text ?? item.knowledgeTag
            self.library.saveProblems(self.problems, notebookId: self.notebookId)
            self.reloadList()
        })
        present(alert, animated: true)
    }

    private func deleteProblem(_ item: SFProblemMeta) {
        let alert = UIAlertController(title: "删除题目？", message: item.title, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.problems.removeAll { $0.id == item.id }
            self.library.saveProblems(self.problems, notebookId: self.notebookId)
            self.reloadList()
        })
        present(alert, animated: true)
    }
}

/// WebDAV backup & sync settings backed by Keychain credentials (zero plaintext passwords).
public final class WebDavSettingsViewController: UIViewController {
    private let urlField = UITextField()
    private let userField = UITextField()
    private let passField = UITextField()
    private let statusLabel = UILabel()
    public var onBackupRequested: ((WebDavSyncClient, String, String) async -> String)?
    public var onMergeRequested: ((WebDavSyncClient, String, String, String) async -> String)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "WebDAV 云同步"
        view.backgroundColor = .systemGroupedBackground

        urlField.placeholder = "https://dav.example.com/sampifolio/"
        urlField.text = UserDefaults.standard.string(forKey: "sf.webdav.url") ?? ""
        urlField.borderStyle = .roundedRect
        urlField.autocapitalizationType = .none
        urlField.keyboardType = .URL

        userField.placeholder = "用户名"
        userField.text = UserDefaults.standard.string(forKey: "sf.webdav.user") ?? ""
        userField.borderStyle = .roundedRect
        userField.autocapitalizationType = .none

        passField.placeholder = "密码（加密存入 Keychain）"
        passField.isSecureTextEntry = true
        passField.borderStyle = .roundedRect
        urlField.addAction(UIAction { [weak self] _ in
            self?.passField.text = nil
        }, for: .editingChanged)
        if let address = urlField.text, !address.isEmpty,
           let saved = KeychainStore.read(key: "webdav-password." + address) ??
               (UserDefaults.standard.string(forKey: "sf.webdav.url") == address &&
                !UserDefaults.standard.bool(forKey: "sf.webdav.url.scoped") ? KeychainStore.read(key: "webdav-password") : nil) {
            passField.text = saved
        }

        statusLabel.numberOfLines = 0
        statusLabel.text = "支持坚果云 / Nextcloud / 自建 WebDAV 同步 `.sfwal` 增量日志。"
        statusLabel.textColor = .secondaryLabel
        statusLabel.font = .preferredFont(forTextStyle: .footnote)

        let testBtn = makeBtn("保存并检测连通性", color: SFDesignTokens.accentBlue) { [weak self] in
            self?.testConnection()
        }
        let backupBtn = makeBtn("立即上传备份当前笔记本", color: .systemGreen) { [weak self] in
            self?.triggerBackup()
        }
        let mergeBtn = makeBtn("下载并合并设备日志", color: .systemIndigo) { [weak self] in
            self?.promptMerge()
        }

        let stack = UIStackView(arrangedSubviews: [urlField, userField, passField, testBtn, backupBtn, mergeBtn, statusLabel])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
    }

    private func saveCredentials() -> (URL, String, String)? {
        let raw = urlField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            statusLabel.text = "请输入有效的 WebDAV HTTPS 地址"
            return nil
        }
        let user = userField.text ?? ""
        let pass = passField.text ?? ""
        UserDefaults.standard.set(true, forKey: "sf.webdav.url.scoped")
        UserDefaults.standard.set(raw, forKey: "sf.webdav.url")
        UserDefaults.standard.set(user, forKey: "sf.webdav.user")
        if !pass.isEmpty {
            KeychainStore.save(key: "webdav-password." + raw, value: pass)
        } else {
            KeychainStore.delete(key: "webdav-password." + raw)
        }
        return (url, user, pass)
    }

    private func testConnection() {
        guard let (url, user, pass) = saveCredentials() else { return }
        statusLabel.text = "正在检测 PROPFIND…"
        let client = WebDavSyncClient(endpoint: url)
        Task { @MainActor in
            let res = await client.checkReachability(username: user, password: pass)
            switch res {
            case .reachable: statusLabel.text = "✅ 连接成功，可直接备份同步"
            case .authRequired: statusLabel.text = "⚠️ 服务器可达，但需要认证（401），请核对用户名/密码"
            case .unreachable(let msg): statusLabel.text = "❌ 不可达：\(msg)"
            }
        }
    }

    private func triggerBackup() {
        guard let (url, user, pass) = saveCredentials(), let handler = onBackupRequested else { return }
        statusLabel.text = "正在上传 `.sfwal`…"
        let client = WebDavSyncClient(endpoint: url)
        Task { @MainActor in
            let msg = await handler(client, user, pass)
            statusLabel.text = msg
        }
    }

    private func promptMerge() {
        let alert = UIAlertController(title: "合并设备日志", message: "输入来源设备 UUID", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "设备 UUID"; $0.autocapitalizationType = .none }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "合并", style: .default) { [weak self] _ in
            guard let self = self, let id = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), UUID(uuidString: id) != nil,
                  let (url, user, pass) = self.saveCredentials(), let handler = self.onMergeRequested else {
                self?.statusLabel.text = "请输入有效的设备 UUID，并配置合并回调"
                return
            }
            self.statusLabel.text = "正在下载并合并…"
            Task { @MainActor in self.statusLabel.text = await handler(WebDavSyncClient(endpoint: url), user, pass, id) }
        })
        present(alert, animated: true)
    }

    private func makeBtn(_ title: String, color: UIColor, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        b.backgroundColor = color
        b.setTitleColor(.white, for: .normal)
        b.layer.cornerRadius = 10
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}
