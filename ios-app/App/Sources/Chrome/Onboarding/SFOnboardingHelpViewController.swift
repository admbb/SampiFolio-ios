import UIKit
import SFUIKitDesign

final class SFOnboardingHelpViewController: UITableViewController, UISearchResultsUpdating {
    struct Article {
        let title: String
        let pages: [SFGuidePage]
        let route: SFGuideDestination?
    }
    private let search = UISearchController(searchResultsController: nil)
    private var sections: [(String, [Article])] = []
    var open: ((SFGuideDestination) -> Void)?
    var replay: (() -> Void)?
    var practice: (() -> Void)?

    static var catalog: [(String, [Article])] {
        var groups: [(String, [Article])] = [
            ("快速入门", [Article(title: "快速认识工作区", pages: [], route: nil),
                         Article(title: "动手练习", pages: [], route: nil)]),
            ("数学教学场景", [
                scenario("讲解一道试题", .插入, ["插入题目图片，裁剪到题干范围。", "留出空白，手写分析与推导。", "套索整理步骤，在更多菜单中导出 PDF。"]),
                scenario("把手写转成公式", .套索, ["圈选一条完整公式。", "选择公式识别，校对分式、上下标。", "确认后插入公式卡片。"]),
                scenario("互动讲解函数", .mini(.geoGebraEditor), ["在绘图模式输入 y=x²。", "调整视口，插入当前笔记。", "重新打开卡片，改变系数并观察图像。"]),
                scenario("试卷与题解对照", .mini(.splitCompareView), ["打开试卷，选择另一份笔记。", "左右独立翻页，在右边演算。", "关闭对照栏，恢复完整画布。"]),
                scenario("遮盖答案提问", .套索, ["写下题目和答案。", "套索圈选答案，添加遮盖胶带。", "提问后轻点胶带核对答案。"]),
                scenario("AI 辅助解题", .mini(.aiTutorDrawer), ["套索圈选题目，选择助教。", "确认附件和服务配置后再发送。", "核对推导与答案，选取有用内容插入笔记。"])
            ]),
            ("工具导览", SFMiniTourID.allCases.map { Article(title: $0.guide.name, pages: $0.guide.pages, route: .mini($0)) })
        ]
        for category in SFContextualTipID.Category.allCases {
            let items = SFContextualTipID.allCases.filter { $0.category == category }.map {
                Article(title: $0.guide.page.title, pages: [$0.guide.page], route: $0.guide.destination)
            }
            groups.append((category.rawValue, items))
        }
        return groups
    }
    private static func scenario(_ title: String, _ route: SFGuideDestination, _ steps: [String]) -> Article {
        Article(title: title, pages: steps.enumerated().map { SFGuidePage("第 \($0.offset + 1) 步", $0.element) }, route: route)
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "使用指南"
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "搜索功能、手势或场景"
        navigationItem.searchController = search
        definesPresentationContext = true
        updateSearchResults(for: search)
    }
    @objc private func close() { navigationController?.dismiss(animated: true) }
    func updateSearchResults(for searchController: UISearchController) {
        let q = searchController.searchBar.text ?? ""
        sections = Self.catalog.compactMap { section, articles in
            let matches = articles.filter { article in
                q.isEmpty || section.localizedCaseInsensitiveContains(q) || article.title.localizedCaseInsensitiveContains(q) ||
                    article.pages.contains { $0.detail.localizedCaseInsensitiveContains(q) || $0.title.localizedCaseInsensitiveContains(q) }
            }
            return matches.isEmpty ? nil : (section, matches)
        }
        tableView.reloadData()
    }
    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].1.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].0 }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = sections[indexPath.section].1[indexPath.row].title
        cell.accessoryType = .disclosureIndicator
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let article = sections[indexPath.section].1[indexPath.row]
        search.isActive = false
        guard let route = article.route else {
            navigationController?.dismiss(animated: true, completion: article.title == "动手练习" ? practice : replay)
            return
        }
        let detail = UIViewController()
        detail.title = article.title
        detail.view.backgroundColor = .systemGroupedBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        detail.view.addSubview(scroll)
        let glass = SFGlassMaterialView(shape: .rounded(20))
        glass.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(glass)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 14
        glass.contentView.addSubview(stack)
        for page in article.pages {
            stack.addArrangedSubview(SFGuideSurface.label(page.title, size: 17, bold: true))
            stack.addArrangedSubview(SFGuideSurface.label(page.detail, size: 16))
        }
        let title: String
        switch route {
        case .mini(.refPdfWindow), .mini(.videoWindow), .mini(.splitCompareView): title = "打开选择入口"
        case .mini: title = "打开并查看导览"
        default: title = "定位功能"
        }
        stack.addArrangedSubview(SFGuideSurface.action(title, filled: true) { [weak self] in
            guard let self else { return }
            let action = self.open
            self.navigationController?.dismiss(animated: true) { action?(route) }
        })
        let related = SFContextualTipID.allCases.filter {
            $0.guide.destination == route && $0.guide.page.title != article.title
        }
        if !related.isEmpty {
            stack.addArrangedSubview(SFGuideSurface.label("相关技巧", size: 16, bold: true))
            for id in related {
                stack.addArrangedSubview(SFGuideSurface.label(id.guide.page.detail, size: 14))
            }
        }
        let safe = detail.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor), scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            glass.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            glass.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            glass.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            glass.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            glass.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
            stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -18)
        ])
        navigationController?.pushViewController(detail, animated: true)
    }
}
