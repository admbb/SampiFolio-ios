import UIKit
import PhotosUI
import UniformTypeIdentifiers
import SFModel
import SFStorage
import SFUIKitDesign

/// Reusable physical-book-style cover thumbnail shared by the bookshelf drawer and cover picker sheet.
final class NotebookCoverThumbnailView: UIView {
    private static let imageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private static let cacheLock = NSLock()
    private static var pathToKeys: [String: Set<NSString>] = [:]

    private let baseView = UIView()
    private let coverImageView = UIImageView()
    private let spineView = UIView()
    private let spineCrease = UIView()
    private let paperPatternIcon = UIImageView()
    private let pageEdgeView = UIView()
    private let innerHighlight = UIView()
    private var loadedFileKey: String?

    var cornerRadius: CGFloat = 6 {
        didSet { updateCorners() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.14
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 1, height: 2)

        baseView.clipsToBounds = true
        baseView.layer.cornerCurve = .continuous
        baseView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(baseView)

        coverImageView.contentMode = .scaleAspectFill
        coverImageView.clipsToBounds = true
        coverImageView.isHidden = true
        coverImageView.translatesAutoresizingMaskIntoConstraints = false
        baseView.addSubview(coverImageView)

        spineView.translatesAutoresizingMaskIntoConstraints = false
        baseView.addSubview(spineView)

        spineCrease.backgroundColor = UIColor.black.withAlphaComponent(0.14)
        spineCrease.translatesAutoresizingMaskIntoConstraints = false
        baseView.addSubview(spineCrease)

        paperPatternIcon.contentMode = .scaleAspectFit
        paperPatternIcon.tintColor = UIColor.white.withAlphaComponent(0.24)
        paperPatternIcon.translatesAutoresizingMaskIntoConstraints = false
        baseView.addSubview(paperPatternIcon)

        pageEdgeView.backgroundColor = UIColor.white.withAlphaComponent(0.72)
        pageEdgeView.translatesAutoresizingMaskIntoConstraints = false
        baseView.addSubview(pageEdgeView)

        innerHighlight.isUserInteractionEnabled = false
        innerHighlight.layer.cornerCurve = .continuous
        innerHighlight.layer.borderWidth = 0.5
        innerHighlight.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        innerHighlight.translatesAutoresizingMaskIntoConstraints = false
        baseView.addSubview(innerHighlight)

        let spineWidth = spineView.widthAnchor.constraint(equalToConstant: 4)
        spineWidth.identifier = "spineWidth"
        NSLayoutConstraint.activate([
            baseView.topAnchor.constraint(equalTo: topAnchor),
            baseView.bottomAnchor.constraint(equalTo: bottomAnchor),
            baseView.leadingAnchor.constraint(equalTo: leadingAnchor),
            baseView.trailingAnchor.constraint(equalTo: trailingAnchor),

            coverImageView.topAnchor.constraint(equalTo: baseView.topAnchor),
            coverImageView.bottomAnchor.constraint(equalTo: baseView.bottomAnchor),
            coverImageView.leadingAnchor.constraint(equalTo: baseView.leadingAnchor),
            coverImageView.trailingAnchor.constraint(equalTo: baseView.trailingAnchor),

            spineView.topAnchor.constraint(equalTo: baseView.topAnchor),
            spineView.bottomAnchor.constraint(equalTo: baseView.bottomAnchor),
            spineView.leadingAnchor.constraint(equalTo: baseView.leadingAnchor),
            spineWidth,

            spineCrease.topAnchor.constraint(equalTo: baseView.topAnchor),
            spineCrease.bottomAnchor.constraint(equalTo: baseView.bottomAnchor),
            spineCrease.leadingAnchor.constraint(equalTo: spineView.trailingAnchor),
            spineCrease.widthAnchor.constraint(equalToConstant: 0.75),

            paperPatternIcon.centerXAnchor.constraint(equalTo: baseView.centerXAnchor, constant: 1),
            paperPatternIcon.centerYAnchor.constraint(equalTo: baseView.centerYAnchor),
            paperPatternIcon.widthAnchor.constraint(equalTo: baseView.widthAnchor, multiplier: 0.44),
            paperPatternIcon.heightAnchor.constraint(equalTo: paperPatternIcon.widthAnchor),

            pageEdgeView.topAnchor.constraint(equalTo: baseView.topAnchor, constant: 2),
            pageEdgeView.bottomAnchor.constraint(equalTo: baseView.bottomAnchor, constant: -2),
            pageEdgeView.trailingAnchor.constraint(equalTo: baseView.trailingAnchor),
            pageEdgeView.widthAnchor.constraint(equalToConstant: 1.5),

            innerHighlight.topAnchor.constraint(equalTo: baseView.topAnchor),
            innerHighlight.bottomAnchor.constraint(equalTo: baseView.bottomAnchor),
            innerHighlight.leadingAnchor.constraint(equalTo: baseView.leadingAnchor),
            innerHighlight.trailingAnchor.constraint(equalTo: baseView.trailingAnchor)
        ])
        updateCorners()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func updateCorners() {
        baseView.layer.cornerRadius = cornerRadius
        innerHighlight.layer.cornerRadius = cornerRadius
        layer.shadowPath = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
        let isLarge = bounds.width >= 60
        if let w = spineView.constraints.first(where: { $0.identifier == "spineWidth" }) {
            w.constant = isLarge ? 6 : 4
        }
        pageEdgeView.isHidden = false
    }

    func configure(
        cover: SFBookCover,
        paperStyle: SFPaperStyle,
        customImage: UIImage? = nil,
        customImageFileName: String? = nil,
        library: NotebookLibraryStore? = nil
    ) {
        let baseColor = Self.coverColor(cover)
        baseView.backgroundColor = baseColor
        spineView.backgroundColor = Self.darkerSpineColor(cover)
        paperPatternIcon.image = Self.patternImage(paperStyle)

        if let customImage {
            loadedFileKey = nil
            coverImageView.image = customImage
            coverImageView.isHidden = false
            spineView.isHidden = true
            spineCrease.backgroundColor = UIColor.black.withAlphaComponent(0.18)
            paperPatternIcon.isHidden = true
            pageEdgeView.isHidden = false
            return
        }

        if let fileName = customImageFileName,
           let store = library,
           let url = store.coverImageURL(fileName: fileName) {
            let path = url.path
            let key = Self.cacheKey(for: url)
            loadedFileKey = key
            if let cached = Self.imageCache.object(forKey: key as NSString) {
                coverImageView.image = cached
                coverImageView.isHidden = false
                spineView.isHidden = true
                spineCrease.backgroundColor = UIColor.black.withAlphaComponent(0.18)
                paperPatternIcon.isHidden = true
                return
            }
            // Show default cover while loading from disk asynchronously.
            showDefaultCover()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let data = try? Data(contentsOf: url),
                      let image = UIImage(data: data) else { return }
                let nsKey = key as NSString
                let cost = Self.imageCost(image)
                DispatchQueue.main.async { [weak self] in
                    Self.storeInCache(image, forPath: path, key: nsKey, cost: cost)
                    guard let self, self.loadedFileKey == key else { return }
                    self.coverImageView.image = image
                    self.coverImageView.isHidden = false
                    self.spineView.isHidden = true
                    self.spineCrease.backgroundColor = UIColor.black.withAlphaComponent(0.18)
                    self.paperPatternIcon.isHidden = true
                }
            }
            return
        }

        loadedFileKey = nil
        showDefaultCover()
    }

    private static func cacheKey(for url: URL) -> String {
        let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = vals?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let size = vals?.fileSize ?? 0
        return "\(url.path)#\(mtime)#\(size)"
    }

    private static func imageCost(_ image: UIImage) -> Int {
        if let cg = image.cgImage {
            return cg.bytesPerRow * cg.height
        }
        return Int(image.size.width * image.scale * image.size.height * image.scale * 4)
    }

    private static func storeInCache(_ image: UIImage, forPath path: String, key: NSString, cost: Int) {
        imageCache.setObject(image, forKey: key, cost: cost)
        cacheLock.lock()
        pathToKeys[path, default: []].insert(key)
        cacheLock.unlock()
    }

    private func showDefaultCover() {
        coverImageView.image = nil
        coverImageView.isHidden = true
        spineView.isHidden = false
        spineCrease.backgroundColor = UIColor.black.withAlphaComponent(0.14)
        paperPatternIcon.isHidden = false
    }

    static func invalidateCache(for url: URL?) {
        guard let url else { return }
        invalidateCache(forPath: url.path)
    }

    static func invalidateCache(forPath path: String) {
        cacheLock.lock()
        let keys = pathToKeys.removeValue(forKey: path) ?? []
        cacheLock.unlock()
        imageCache.removeObject(forKey: path as NSString)
        for key in keys {
            imageCache.removeObject(forKey: key)
        }
    }

    static func clearCache() {
        cacheLock.lock()
        pathToKeys.removeAll()
        cacheLock.unlock()
        imageCache.removeAllObjects()
    }

    static func cachedImageForTesting(for url: URL) -> UIImage? {
        imageCache.object(forKey: cacheKey(for: url) as NSString)
    }

    static func coverColor(_ cover: SFBookCover) -> UIColor {
        switch cover {
        case .navy: return UIColor(red: 0.11, green: 0.16, blue: 0.27, alpha: 1.0)
        case .emerald: return UIColor(red: 0.10, green: 0.42, blue: 0.30, alpha: 1.0)
        case .burgundy: return UIColor(red: 0.52, green: 0.15, blue: 0.23, alpha: 1.0)
        case .amber: return UIColor(red: 0.74, green: 0.45, blue: 0.12, alpha: 1.0)
        case .slate: return UIColor(red: 0.33, green: 0.38, blue: 0.45, alpha: 1.0)
        case .indigo: return UIColor(red: 0.24, green: 0.25, blue: 0.55, alpha: 1.0)
        case .sage: return UIColor(red: 0.40, green: 0.49, blue: 0.42, alpha: 1.0)
        case .terracotta: return UIColor(red: 0.69, green: 0.32, blue: 0.22, alpha: 1.0)
        }
    }

    private static func darkerSpineColor(_ cover: SFBookCover) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard coverColor(cover).getHue(&h, saturation: &s, brightness: &b, alpha: &a) else {
            return UIColor.black.withAlphaComponent(0.28)
        }
        return UIColor(hue: h, saturation: min(1, s * 1.1), brightness: max(0.08, b * 0.72), alpha: 1.0)
    }

    private static func patternImage(_ style: SFPaperStyle) -> UIImage? {
        let cfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        switch style {
        case .grid, .engineering, .trigonometric, .oblique, .polar: return UIImage(systemName: "squareshape.split.2x2", withConfiguration: cfg)
        case .lined, .cornell, .threeColumns: return UIImage(systemName: "text.alignleft", withConfiguration: cfg)
        case .dot: return UIImage(systemName: "circle.grid.2x2", withConfiguration: cfg)
        case .numberLines: return UIImage(systemName: "ruler", withConfiguration: cfg)
        case .blank: return UIImage(systemName: "doc", withConfiguration: cfg)
        }
    }
}

/// Pure UIKit modal sheet for creating a notebook or changing an existing notebook's cover.
final class NewNotebookSheetViewController: UIViewController, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    enum Mode {
        case create(defaultStyle: SFPaperStyle)
        case editCover(notebook: SFNotebookMeta, library: NotebookLibraryStore)
    }

    var onCreate: ((_ title: String, _ subject: String, _ cover: SFBookCover, _ customCoverJPEG: Data?, _ style: SFPaperStyle) -> Void)?
    var onSaveCover: ((_ cover: SFBookCover, _ customCoverJPEG: Data?, _ clearCustomCover: Bool) -> Void)?

    private let mode: Mode
    private let previewView = NotebookCoverThumbnailView()
    private let titleField = UITextField()
    private let subjectField = UITextField()
    private let paperSeg = UISegmentedControl(items: ["方格", "横线", "点阵", "空白"])
    private let paperStyles: [SFPaperStyle] = [.grid, .lined, .dot, .blank]
    private var swatchButtons: [SFBookCover: UIControl] = [:]
    private let restoreDefaultBtn = UIButton(type: .system)
    private let uploadStatusLabel = UILabel()
    private let confirmBtn = UIButton(type: .system)

    private var selectedCover: SFBookCover = .navy
    private var selectedStyle: SFPaperStyle = .grid
    private var customCoverImage: UIImage?
    private var customCoverJPEG: Data?
    private var clearExistingCustomCover = false
    private var coverRequest = UUID()

    private func resetCoverRequest(loading: Bool = false) {
        coverRequest = UUID()
        confirmBtn.isEnabled = !loading
        uploadStatusLabel.text = loading ? "正在处理封面图片…" : ""
    }

    private var editingNotebook: SFNotebookMeta? {
        if case let .editCover(nb, _) = mode { return nb }
        return nil
    }

    private var editingLibrary: NotebookLibraryStore? {
        if case let .editCover(_, lib) = mode { return lib }
        return nil
    }

    private var isEditCoverOnly: Bool { editingNotebook != nil }

    init(mode: Mode) {
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
        switch mode {
        case .create(let defaultStyle):
            self.selectedStyle = paperStyles.contains(defaultStyle) ? defaultStyle : .grid
            self.title = "新建笔记"
        case .editCover(let notebook, _):
            self.selectedCover = notebook.cover
            self.selectedStyle = notebook.paperStyle
            self.title = "更换封面"
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 460, height: isEditCoverOnly ? 440 : 600)
        view.backgroundColor = .clear

        let glass = SFGlassMaterialView(shape: .rounded(24), fallbackColor: SFDesignTokens.formBackground, showsFallbackBorder: false)
        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.isUserInteractionEnabled = false
        view.addSubview(glass)

        let titleLabel = UILabel()
        titleLabel.text = isEditCoverOnly ? "更换封面" : "新建笔记"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.accessibilityTraits = .header

        let closeBtn = SFDesignTokens.makeGlassCircleHeaderButton(symbol: "xmark", accessibilityLabel: "关闭") { [weak self] in
            self?.dismiss(animated: true)
        }

        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), closeBtn])
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive

        let content = UIStackView()
        content.axis = .vertical
        content.spacing = 14
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)

        // Centered live cover preview
        previewView.cornerRadius = 10
        previewView.translatesAutoresizingMaskIntoConstraints = false
        let previewWrap = UIView()
        previewWrap.translatesAutoresizingMaskIntoConstraints = false
        previewWrap.addSubview(previewView)
        NSLayoutConstraint.activate([
            previewView.widthAnchor.constraint(equalToConstant: 76),
            previewView.heightAnchor.constraint(equalToConstant: 100),
            previewView.topAnchor.constraint(equalTo: previewWrap.topAnchor, constant: 2),
            previewView.bottomAnchor.constraint(equalTo: previewWrap.bottomAnchor, constant: -2),
            previewView.centerXAnchor.constraint(equalTo: previewWrap.centerXAnchor)
        ])
        content.addArrangedSubview(previewWrap)

        if !isEditCoverOnly {
            configureTextField(titleField, placeholder: "标题（如：导数专题）")
            configureTextField(subjectField, placeholder: "学科（如：高等数学）")
            content.addArrangedSubview(titleField)
            content.addArrangedSubview(subjectField)

            let subjectChips = UIStackView()
            subjectChips.spacing = 6
            subjectChips.alignment = .center
            for name in ["高等数学", "线性代数", "物理", "通用"] {
                let chip = makeSubjectChip(name)
                subjectChips.addArrangedSubview(chip)
            }
            subjectChips.addArrangedSubview(UIView())
            content.addArrangedSubview(subjectChips)
        }

        // Cover color grid (8 built-in colors + upload entry)
        let coverHeader = UILabel()
        coverHeader.text = "选择封面"
        coverHeader.font = .systemFont(ofSize: 12, weight: .semibold)
        coverHeader.textColor = .secondaryLabel
        content.addArrangedSubview(coverHeader)

        let grid = buildCoverGrid()
        content.addArrangedSubview(grid)

        // Restore default button & status
        restoreDefaultBtn.setTitle("恢复默认封面", for: .normal)
        restoreDefaultBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        restoreDefaultBtn.tintColor = SFDesignTokens.brandAccent
        restoreDefaultBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.resetCoverRequest()
            self.customCoverImage = nil
            self.customCoverJPEG = nil
            self.clearExistingCustomCover = true
            self.updatePreview()
        }, for: .touchUpInside)

        uploadStatusLabel.font = .systemFont(ofSize: 11, weight: .regular)
        uploadStatusLabel.textColor = .secondaryLabel
        uploadStatusLabel.text = ""
        let restoreRow = UIStackView(arrangedSubviews: [uploadStatusLabel, UIView(), restoreDefaultBtn])
        restoreRow.alignment = .center
        content.addArrangedSubview(restoreRow)

        if !isEditCoverOnly {
            let styleHeader = UILabel()
            styleHeader.text = "默认纸张样式"
            styleHeader.font = .systemFont(ofSize: 12, weight: .semibold)
            styleHeader.textColor = .secondaryLabel
            content.addArrangedSubview(styleHeader)

            if let idx = paperStyles.firstIndex(of: selectedStyle) {
                paperSeg.selectedSegmentIndex = idx
            } else {
                paperSeg.selectedSegmentIndex = 0
            }
            paperSeg.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let idx = max(0, min(self.paperStyles.count - 1, self.paperSeg.selectedSegmentIndex))
                self.selectedStyle = self.paperStyles[idx]
                self.updatePreview()
            }, for: .valueChanged)
            paperSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
            content.addArrangedSubview(paperSeg)
        }

        // Fixed footer CTA
        let footerSep = UIView()
        footerSep.backgroundColor = SFDesignTokens.hairlineBorder
        footerSep.translatesAutoresizingMaskIntoConstraints = false

        var cfg = UIButton.Configuration.filled()
        cfg.title = isEditCoverOnly ? "保存封面" : "创建笔记本"
        cfg.baseBackgroundColor = SFDesignTokens.brandAccent
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .capsule
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 15, weight: .semibold)
            return copy
        }
        confirmBtn.configuration = cfg
        confirmBtn.translatesAutoresizingMaskIntoConstraints = false
        confirmBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        confirmBtn.addAction(UIAction { [weak self] _ in self?.handleConfirm() }, for: .touchUpInside)

        view.addSubview(header)
        view.addSubview(scroll)
        view.addSubview(footerSep)
        view.addSubview(confirmBtn)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: view.topAnchor),
            glass.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            header.heightAnchor.constraint(equalToConstant: 44),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footerSep.topAnchor),

            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),

            footerSep.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footerSep.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footerSep.heightAnchor.constraint(equalToConstant: 0.5),
            footerSep.bottomAnchor.constraint(equalTo: confirmBtn.topAnchor, constant: -12),

            confirmBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            confirmBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            confirmBtn.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -14)
        ])

        updateSwatchSelection()
        updatePreview()
    }

    private func configureTextField(_ field: UITextField, placeholder: String) {
        field.placeholder = placeholder
        field.font = .systemFont(ofSize: 14, weight: .regular)
        field.textColor = .label
        field.backgroundColor = SFDesignTokens.surfaceSecondary
        field.layer.cornerRadius = 11
        field.layer.cornerCurve = .continuous
        field.clearButtonMode = .whileEditing
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        field.leftViewMode = .always
        field.heightAnchor.constraint(equalToConstant: 38).isActive = true
    }

    private func makeSubjectChip(_ name: String) -> UIButton {
        let b = UIButton(type: .system)
        var cfg = UIButton.Configuration.filled()
        cfg.title = name
        cfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
        cfg.baseForegroundColor = .secondaryLabel
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 12, weight: .medium)
            return copy
        }
        b.configuration = cfg
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        b.addAction(UIAction { [weak self] _ in
            self?.subjectField.text = name
        }, for: .touchUpInside)
        return b
    }

    private func buildCoverGrid() -> UIStackView {
        let container = UIStackView()
        container.axis = .vertical
        container.spacing = 8

        let allItems = SFBookCover.allCases
        var cells: [UIView] = allItems.map { makeSwatchControl(for: $0) }
        cells.append(makeUploadCard())

        // 3 columns × 3 rows (8 colors + 1 upload card = 9)
        let cols = 3
        for rowStart in stride(from: 0, to: cells.count, by: cols) {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 8
            row.distribution = .fillEqually
            for c in 0..<cols {
                let idx = rowStart + c
                if idx < cells.count {
                    row.addArrangedSubview(cells[idx])
                } else {
                    row.addArrangedSubview(UIView())
                }
            }
            container.addArrangedSubview(row)
        }
        return container
    }

    private func makeSwatchControl(for cover: SFBookCover) -> UIControl {
        let control = UIControl()
        control.layer.cornerRadius = 12
        control.layer.cornerCurve = .continuous
        control.backgroundColor = SFDesignTokens.surfaceElevated
        control.layer.borderWidth = 1
        control.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        control.heightAnchor.constraint(equalToConstant: 46).isActive = true
        control.accessibilityLabel = "\(cover.rawValue)封面"

        let swatch = UIView()
        swatch.isUserInteractionEnabled = false
        swatch.backgroundColor = NotebookCoverThumbnailView.coverColor(cover)
        swatch.layer.cornerRadius = 6
        swatch.layer.cornerCurve = .continuous
        swatch.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = UILabel()
        nameLabel.isUserInteractionEnabled = false
        nameLabel.text = cover.rawValue
        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nameLabel.textColor = .label
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)))
        check.isUserInteractionEnabled = false
        check.tintColor = SFDesignTokens.brandAccent
        check.tag = 901
        check.isHidden = true
        check.translatesAutoresizingMaskIntoConstraints = false

        control.addSubview(swatch)
        control.addSubview(nameLabel)
        control.addSubview(check)
        NSLayoutConstraint.activate([
            swatch.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 8),
            swatch.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            swatch.widthAnchor.constraint(equalToConstant: 20),
            swatch.heightAnchor.constraint(equalToConstant: 28),

            nameLabel.leadingAnchor.constraint(equalTo: swatch.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: check.leadingAnchor, constant: -2),

            check.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -6),
            check.topAnchor.constraint(equalTo: control.topAnchor, constant: 6)
        ])

        control.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.resetCoverRequest()
            self.selectedCover = cover
            self.customCoverImage = nil
            self.customCoverJPEG = nil
            self.clearExistingCustomCover = true
            self.updateSwatchSelection()
            self.updatePreview()
        }, for: .touchUpInside)

        swatchButtons[cover] = control
        return control
    }

    private func makeUploadCard() -> UIButton {
        let b = UIButton(type: .system)
        b.backgroundColor = SFDesignTokens.surfaceSecondary
        b.layer.cornerRadius = 12
        b.layer.cornerCurve = .continuous
        b.layer.borderWidth = 1
        b.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        b.heightAnchor.constraint(equalToConstant: 46).isActive = true

        var cfg = UIButton.Configuration.plain()
        cfg.title = "上传封面"
        cfg.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        cfg.imagePadding = 4
        cfg.baseForegroundColor = SFDesignTokens.brandAccent
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 12, weight: .semibold)
            return copy
        }
        b.configuration = cfg
        b.showsMenuAsPrimaryAction = true
        b.menu = UIMenu(children: [
            UIAction(title: "从相册选择", image: UIImage(systemName: "photo")) { [weak self] _ in
                self?.presentPhotoPicker()
            },
            UIAction(title: "从文件选择", image: UIImage(systemName: "folder")) { [weak self] _ in
                self?.presentFilePicker()
            }
        ])
        return b
    }

    private func updateSwatchSelection() {
        let hasCustom = customCoverImage != nil || (!clearExistingCustomCover && editingNotebook?.customCoverImageName != nil)
        for (cover, ctrl) in swatchButtons {
            let isSelected = !hasCustom && cover == selectedCover
            ctrl.layer.borderWidth = isSelected ? 2 : 1
            ctrl.layer.borderColor = isSelected
                ? SFDesignTokens.brandAccent.cgColor
                : SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
            ctrl.viewWithTag(901)?.isHidden = !isSelected
        }
        restoreDefaultBtn.isHidden = !hasCustom
    }

    private func updatePreview() {
        if let customCoverImage {
            previewView.configure(cover: selectedCover, paperStyle: selectedStyle, customImage: customCoverImage)
        } else if !clearExistingCustomCover,
                  let nb = editingNotebook,
                  let lib = editingLibrary,
                  let fileName = nb.customCoverImageName {
            previewView.configure(cover: selectedCover, paperStyle: selectedStyle, customImageFileName: fileName, library: lib)
        } else {
            previewView.configure(cover: selectedCover, paperStyle: selectedStyle)
        }
        updateSwatchSelection()
    }

    private func presentPhotoPicker() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func presentFilePicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.canLoadObject(ofClass: UIImage.self) else { return }
        resetCoverRequest(loading: true)
        let request = coverRequest
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let image = object as? UIImage else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.coverRequest == request else { return }
                    self.confirmBtn.isEnabled = true
                    self.uploadStatusLabel.text = "无法读取所选图片"
                }
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.coverRequest == request else { return }
                self.processUploadedCover(image, request: request)
            }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        resetCoverRequest(loading: true)
        let request = coverRequest
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.coverRequest == request else { return }
                    self.confirmBtn.isEnabled = true
                    self.uploadStatusLabel.text = "无法读取所选图片"
                }
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.coverRequest == request else { return }
                self.processUploadedCover(image, request: request)
            }
        }
    }

    private func processUploadedCover(_ source: UIImage, request: UUID) {
        guard source.size.width > 0, source.size.height > 0 else {
            confirmBtn.isEnabled = true
            uploadStatusLabel.text = "图片尺寸无效"
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Downsample safely to max 480×640 px aspect-fill at 1.0 scale.
            let targetSize = CGSize(width: 480, height: 640)
            let srcSize = source.size
            let scale = max(targetSize.width / srcSize.width, targetSize.height / srcSize.height)
            let drawSize = CGSize(width: srcSize.width * scale, height: srcSize.height * scale)
            let drawOrigin = CGPoint(x: (targetSize.width - drawSize.width) * 0.5, y: (targetSize.height - drawSize.height) * 0.5)

            guard let rendered = SFDesignTokens.renderSRGBImage(size: targetSize, scale: 1.0, opaque: true, draw: { _ in
                source.draw(in: CGRect(origin: drawOrigin, size: drawSize))
            }) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.coverRequest == request else { return }
                    self.confirmBtn.isEnabled = true
                    self.uploadStatusLabel.text = "封面压缩失败"
                }
                return
            }
            let jpeg = rendered.jpegData(compressionQuality: 0.82)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.coverRequest == request else { return }
                self.confirmBtn.isEnabled = true
                guard let jpeg else {
                    self.uploadStatusLabel.text = "封面压缩失败"
                    return
                }
                self.customCoverImage = rendered
                self.customCoverJPEG = jpeg
                self.clearExistingCustomCover = false
                self.uploadStatusLabel.text = "已选择自定义封面"
                self.updatePreview()
            }
        }
    }

    private func handleConfirm() {
        switch mode {
        case .create:
            let t = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let s = subjectField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            dismiss(animated: true) { [onCreate, selectedCover, customCoverJPEG, selectedStyle] in
                onCreate?(t.isEmpty ? "新建笔记" : t, s.isEmpty ? "数学" : s, selectedCover, customCoverJPEG, selectedStyle)
            }
        case .editCover:
            dismiss(animated: true) { [onSaveCover, selectedCover, customCoverJPEG, clearExistingCustomCover] in
                onSaveCover?(selectedCover, customCoverJPEG, clearExistingCustomCover)
            }
        }
    }
}
