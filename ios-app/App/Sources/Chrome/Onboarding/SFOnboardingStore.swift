import Foundation

public enum SFMiniTourID: String, CaseIterable {
    case floatingShell, mathToolboxHub, aiTutorDrawer, geoGebraEditor, scratchpadWindow
    case scientificCalcPanel, excalidrawLibrary, floatingBrowser, slidevPresentation
    case pythonWorkbench, splitCompareView, videoWindow, refPdfWindow, formulaWindow
    case problemWindow, modelOcrWindow

    var automatic: Bool {
        switch self {
        case .floatingShell, .mathToolboxHub, .aiTutorDrawer, .geoGebraEditor,
             .slidevPresentation, .pythonWorkbench, .splitCompareView: return true
        default: return false
        }
    }
}

public enum SFContextualTipID: String, CaseIterable {
    case twoFingerUndoGesture, eraserClearPage, smartShapeHold, dockDragEdge, equalsAlignGuide, quickToolsCustomize
    case lassoSelectionActions, cardResizeAndRotate, imageCropAndMark, excalidrawLibrary, handwritingScratchpad, maskTapeReveal
    case geoGebraReopenEdit, importGgbFile, slidevPresentationMode, pythonRunnerTip, formulaLibraryAndCalc
    case ocrModelManager, floatingBrowser, videoLauncher
    case aiTutorStreamActions, pageSummaryAndTagging, referenceShelfDrag, referencePdfPin, splitCompareMode, commandSheetShortcut
    case collabRoomQR, handoutPdfExport, trashRecoveryTip, webDavSyncBackup

    public enum Category: String, CaseIterable {
        case ink = "书写与手势", cards = "套索与排版", math = "数学工作台", study = "助教与学习", data = "协作与数据"
    }
    public var category: Category {
        switch self {
        case .twoFingerUndoGesture, .eraserClearPage, .smartShapeHold, .dockDragEdge, .equalsAlignGuide, .quickToolsCustomize: return .ink
        case .lassoSelectionActions, .cardResizeAndRotate, .imageCropAndMark, .excalidrawLibrary, .handwritingScratchpad, .maskTapeReveal: return .cards
        case .geoGebraReopenEdit, .importGgbFile, .slidevPresentationMode, .pythonRunnerTip, .formulaLibraryAndCalc, .ocrModelManager, .floatingBrowser, .videoLauncher: return .math
        case .aiTutorStreamActions, .pageSummaryAndTagging, .referenceShelfDrag, .referencePdfPin, .splitCompareMode, .commandSheetShortcut: return .study
        case .collabRoomQR, .handoutPdfExport, .trashRecoveryTip, .webDavSyncBackup: return .data
        }
    }
    public var priority: Int {
        switch self {
        case .twoFingerUndoGesture, .eraserClearPage, .smartShapeHold, .dockDragEdge,
             .lassoSelectionActions, .cardResizeAndRotate, .geoGebraReopenEdit, .webDavSyncBackup: return 0
        default: return 1
        }
    }
}

/// One session budget across all workspace scenes. Only guide progress is persisted.
@MainActor
final class SFOnboardingStore {
    static let shared = SFOnboardingStore()
    static let currentTourVersion = 1
    enum Reading: String { case unseen, interrupted, read, confirmed, mastered, disabled }
    enum Preference: String, CaseIterable {
        case tips = "显示操作技巧", tours = "首次打开工具时显示指引", quiet = "课堂演示时自动静默"
        var key: String {
            switch self {
            case .tips: return "tipsEnabled"
            case .tours: return "toursEnabled"
            case .quiet: return "classroomQuiet"
            }
        }
    }
    private let defaults: UserDefaults
    private let prefix = "sf.onboarding."
    private let now: () -> Date
    let testing: Bool
    private var sessionCount = 0
    private var quietUntil = Date.distantPast

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         testing: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil) {
        self.defaults = defaults
        self.now = now
        self.testing = testing
    }
    subscript(setting: Preference) -> Bool {
        get { defaults.object(forKey: prefix + setting.key) as? Bool ?? true }
        set { defaults.set(newValue, forKey: prefix + setting.key) }
    }
    var practiceStep: Int {
        get { defaults.integer(forKey: prefix + "practice") }
        set { defaults.set(newValue, forKey: prefix + "practice") }
    }
    func migrate(existing: Bool) {
        guard defaults.object(forKey: prefix + "initialized") == nil, !testing else { return }
        defaults.set(true, forKey: prefix + "initialized")
        if existing {
            markTourCompleted()
            defaults.set(SFMiniTourID.allCases.map(\.rawValue), forKey: prefix + "completedMiniTourIDs")
        }
    }
    func shouldShowInitialTour() -> Bool {
        !testing && defaults.integer(forKey: prefix + "completedTourVersion") < Self.currentTourVersion
    }
    func markTourCompleted() {
        defaults.set(Self.currentTourVersion, forKey: prefix + "completedTourVersion")
    }
    private func ids(_ key: String) -> Set<String> { Set(defaults.stringArray(forKey: prefix + key) ?? []) }
    private func add(_ id: String, to key: String) {
        var values = ids(key)
        if values.insert(id).inserted { defaults.set(values.sorted(), forKey: prefix + key) }
    }
    func shouldShowMiniTour(_ id: SFMiniTourID) -> Bool {
        !testing && self[.tours] && !ids("completedMiniTourIDs").contains(id.rawValue)
    }
    func markMiniTourCompleted(_ id: SFMiniTourID) { add(id.rawValue, to: "completedMiniTourIDs") }
    func finishedGuide() { quietUntil = now().addingTimeInterval(120) }
    func state(_ id: SFContextualTipID) -> Reading {
        Reading(rawValue: defaults.string(forKey: prefix + "state." + id.rawValue) ?? "") ?? .unseen
    }
    func record(_ id: SFContextualTipID, _ value: Reading) {
        if state(id) == value { return }
        defaults.set(value.rawValue, forKey: prefix + "state." + id.rawValue)
        if value != .interrupted && value != .unseen { add(id.rawValue, to: "shownTipIDs") }
    }
    private var dailyCount: Int {
        guard let date = defaults.object(forKey: prefix + "day") as? Date,
              Calendar.current.isDate(date, inSameDayAs: now()) else { return 0 }
        return defaults.integer(forKey: prefix + "daily")
    }
    func shouldShowTip(_ id: SFContextualTipID) -> Bool {
        guard !testing, self[.tips], sessionCount < 3, dailyCount < 5, now() >= quietUntil,
              !ids("shownTipIDs").contains(id.rawValue) else { return false }
        guard let last = defaults.object(forKey: prefix + "lastTipDismissedAt") as? Double else { return true }
        return now().timeIntervalSince1970 - last >= 90
    }
    func markTipShown(_ id: SFContextualTipID, as result: Reading = .read) {
        sessionCount += 1
        defaults.set(dailyCount + 1, forKey: prefix + "daily")
        defaults.set(now(), forKey: prefix + "day")
        defaults.set(now().timeIntervalSince1970, forKey: prefix + "lastTipDismissedAt")
        if state(id) != .mastered {
            record(id, result == .interrupted && state(id) == .interrupted ? .read : result)
        }
    }
    func resetAll() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            if !Preference.allCases.contains(where: { prefix + $0.key == key }) {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.set(true, forKey: prefix + "initialized")
        sessionCount = 0
        quietUntil = .distantPast
    }
}
