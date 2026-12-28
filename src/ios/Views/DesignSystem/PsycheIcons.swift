import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

/// Stable app identifiers. The lookup key is shared by SwiftUI and UIKit.
enum PsycheIcon: String, CaseIterable {
    case home = "psyche_home"
    case more = "psyche_more"
    case folder = "psyche_folder"
    case folderPlus = "psyche_folder_plus"
    case terminal = "psyche_terminal"
    case skills = "psyche_skills"
    case mcp = "psyche_mcp"
    case globe = "psyche_globe"
    case bot = "psyche_bot"
    case sparkles = "psyche_sparkles"
    case thinking = "psyche_thinking"
    case cpu = "psyche_cpu"
    case chart = "psyche_chart"
    case alarm = "psyche_alarm"
    case settings = "psyche_settings"
    case sliders = "psyche_sliders"
    case compose = "psyche_compose"
    case search = "psyche_search"
    case close = "psyche_close"
    case info = "psyche_info"
    case plus = "psyche_plus"
    case mic = "psyche_mic"
    case micFilled = "psyche_mic_filled"
    case composerSend = "psyche_composer_send"
    case arrowUp = "psyche_arrow_up"
    case stop = "psyche_stop"
    case ellipsis = "psyche_ellipsis"
    case copy = "psyche_copy"
    case refresh = "psyche_refresh"
    case sync = "psyche_sync"
    case speaker = "psyche_speaker"
    case branch = "psyche_branch"
    case share = "psyche_share"
    case trash = "psyche_trash"
    case pin = "psyche_pin"
    case cloud = "psyche_cloud"
    case storage = "psyche_storage"
    case serverRack = "psyche_server_rack"
    case network = "psyche_network"
    case shieldCheck = "psyche_shield_check"
    case exclamationShieldFilled = "psyche_exclamation_shield_filled"
    case doc = "psyche_doc"
    case docRichtext = "psyche_doc_richtext"
    case chatBubbles = "psyche_chat_bubbles"
    case groupChat = "psyche_group_chat"
    case chevronRight = "psyche_chevron_right"
    case chevronDown = "psyche_chevron_down"
    case chevronLeft = "psyche_chevron_left"
    case chevronUpDown = "psyche_chevron_up_down"
    case check = "psyche_check"
    case checkCircle = "psyche_check_circle"
    case checkCircleFilled = "psyche_check_circle_filled"
    case checkboxCheckedFilled = "psyche_checkbox_checked_filled"
    case circle = "psyche_circle"
    case diamond = "psyche_diamond"
    case warning = "psyche_warning"
    case warningCircle = "psyche_warning_circle"
    case warningFilled = "psyche_warning_filled"
    case xmarkOctagonFilled = "psyche_xmark_octagon_filled"
    case xmarkBin = "psyche_xmark_bin"
    case pencil = "psyche_pencil"
    case eye = "psyche_eye"
    case eyeSlash = "psyche_eye_slash"
    case externalLink = "psyche_external_link"
    case undo = "psyche_undo"
    case arrowRight = "psyche_arrow_right"
    case arrowUpLeft = "psyche_arrow_up_left"
    case arrowUpRight = "psyche_arrow_up_right"
    case quote = "psyche_quote"
    case ellipsisCircle = "psyche_ellipsis_circle"
    case phone = "psyche_phone"
    case ipad = "psyche_ipad"
    case printer = "psyche_printer"
    case minusCircle = "psyche_minus_circle"
    case minusCircleFilled = "psyche_minus_circle_filled"
    case keyboard = "psyche_keyboard"
    case keyboardHide = "psyche_keyboard_hide"
    case returnKey = "psyche_return_key"
    case code = "psyche_code"
    case camera = "psyche_camera"
    case cameraFilled = "psyche_camera_filled"
    case photo = "psyche_photo"
    case photos = "psyche_photos"
    case speakerMuted = "psyche_speaker_muted"
    case speakerQuiet = "psyche_speaker_quiet"
    case closeCircleFilled = "psyche_close_circle_filled"
    case nosign = "psyche_nosign"
    case pause = "psyche_pause"
    case pauseCircle = "psyche_pause_circle"
    case play = "psyche_play"
    case playCircle = "psyche_play_circle"
    case playCircleFilled = "psyche_play_circle_filled"
    case stopCircle = "psyche_stop_circle"
    case stopCircleFilled = "psyche_stop_circle_filled"
    case clock = "psyche_clock"
    case timer = "psyche_timer"
    case infoCircleFilled = "psyche_info_circle_filled"
    case sun = "psyche_sun"
    case speedometer = "psyche_speedometer"
    case download = "psyche_download"
    case upload = "psyche_upload"
    case expand = "psyche_expand"
    case collapse = "psyche_collapse"
    case closeCircle = "psyche_close_circle"
    case restore = "psyche_restore"
    case routeSplit = "psyche_route_split"
    case viewport = "psyche_viewport"
    case rectangle = "psyche_rectangle"
    case rectangleStackBadgePlus = "psyche_rectangle_stack_badge_plus"
    case cloudUpload = "psyche_cloud_upload"
    case cloudDownload = "psyche_cloud_download"
    case cloudSync = "psyche_cloud_sync"
    case docUpload = "psyche_doc_upload"
    case monitor = "psyche_monitor"
    case pencilLine = "psyche_pencil_line"
    case link = "psyche_link"
    case key = "psyche_key"
    case lock = "psyche_lock"
    case lockFilled = "psyche_lock_filled"
    case chatQuestion = "psyche_chat_question"
    case questionCircle = "psyche_question_circle"
    case dictation = "psyche_dictation"
    case group = "psyche_group"
    case translate = "psyche_translate"
    case map = "psyche_map"
    case palette = "psyche_palette"
    case unlock = "psyche_unlock"
    case paperclip = "psyche_paperclip"
    case plusCircle = "psyche_plus_circle"
    case arrowDown = "psyche_arrow_down"
    case trashSlash = "psyche_trash_slash"
    case command = "psyche_command"
    case pictureInPicture = "psyche_picture_in_picture"
    case textBubble = "psyche_text_bubble"
    case folderShared = "psyche_folder_shared"
    case percent = "psyche_percent"
    case scope = "psyche_scope"
    case person = "psyche_person"
    case personCropCircleFilled = "psyche_person_crop_circle_filled"
    case star = "psyche_star"
    case starFilled = "psyche_star_filled"
    case calendar = "psyche_calendar"
    case cube = "psyche_cube"
    case videoCamera = "psyche_video_camera"
    case photoGenerate = "psyche_photo_generate"
    case videoGenerate = "psyche_video_generate"

    case navFiles = "psyche_nav_files"
    case navTerminal = "psyche_nav_terminal"
    case navSkills = "psyche_nav_skills"
    case navMcp = "psyche_nav_mcp"
    case navBrowser = "psyche_nav_browser"
    case navTools = "psyche_nav_tools"
    case navSubAgents = "psyche_nav_sub_agents"
    case navMemory = "psyche_nav_memory"
    case navProviders = "psyche_nav_providers"
    case navUsage = "psyche_nav_usage"
    case navEnvironment = "psyche_nav_environment"
    case navCloudSync = "psyche_nav_cloud_sync"
    case navBackup = "psyche_nav_backup"
    case navStorage = "psyche_nav_storage"
    case navOpenBrowser = "psyche_nav_open_browser"

    var systemName: String {
        switch self {
        case .home: return "house"
        case .more: return "square.grid.2x2"
        case .folder: return "folder"
        case .folderPlus: return "folder.badge.plus"
        case .terminal: return "terminal"
        case .skills: return "puzzlepiece.extension"
        case .mcp: return "mcp"
        case .globe: return "globe"
        case .bot: return "bot"
        case .sparkles: return "sparkles"
        case .thinking: return "thinking"
        case .cpu: return "cpu"
        case .chart: return "chart.line.uptrend.xyaxis"
        case .alarm: return "alarm"
        case .settings: return "gearshape"
        case .sliders: return "slider.horizontal.3"
        case .compose: return "square.and.pencil"
        case .search: return "magnifyingglass"
        case .close: return "xmark"
        case .info: return "info.circle"
        case .plus: return "plus"
        case .mic: return "mic"
        case .micFilled: return "mic.fill"
        case .composerSend: return "composer.send"
        case .arrowUp: return "arrow.up"
        case .stop: return "stop"
        case .ellipsis: return "ellipsis"
        case .copy: return "doc.on.doc"
        case .refresh: return "arrow.clockwise"
        case .sync: return "arrow.triangle.2.circlepath"
        case .speaker: return "speaker.wave.3"
        case .branch: return "arrow.branch"
        case .share: return "square.and.arrow.up"
        case .trash: return "trash"
        case .pin: return "pin"
        case .cloud: return "icloud"
        case .storage: return "externaldrive"
        case .serverRack: return "server.rack"
        case .network: return "network"
        case .shieldCheck: return "checkmark.shield"
        case .exclamationShieldFilled: return "exclamationmark.shield.fill"
        case .doc: return "doc.text"
        case .docRichtext: return "doc.richtext"
        case .chatBubbles: return "bubble.left.and.bubble.right"
        case .groupChat: return "group.chat"
        case .chevronRight: return "chevron.right"
        case .chevronDown: return "chevron.down"
        case .chevronLeft: return "chevron.left"
        case .chevronUpDown: return "chevron.up.chevron.down"
        case .check: return "checkmark"
        case .checkCircle: return "checkmark.circle"
        case .checkCircleFilled: return "checkmark.circle.fill"
        case .checkboxCheckedFilled: return "checkmark.square.fill"
        case .circle: return "circle"
        case .diamond: return "diamond"
        case .warning: return "exclamationmark.triangle"
        case .warningCircle: return "exclamationmark.circle"
        case .warningFilled: return "exclamationmark.triangle.fill"
        case .xmarkOctagonFilled: return "xmark.octagon.fill"
        case .xmarkBin: return "xmark.bin"
        case .pencil: return "pencil"
        case .eye: return "eye"
        case .eyeSlash: return "eye.slash"
        case .externalLink: return "arrow.up.right.square"
        case .undo: return "arrow.uturn.backward"
        case .arrowRight: return "arrow.right"
        case .arrowUpLeft: return "arrow.up.left"
        case .arrowUpRight: return "arrow.up.right"
        case .quote: return "text.quote"
        case .ellipsisCircle: return "ellipsis.circle"
        case .phone: return "iphone"
        case .ipad: return "ipad"
        case .printer: return "printer"
        case .minusCircle: return "minus.circle"
        case .minusCircleFilled: return "minus.circle.fill"
        case .keyboard: return "keyboard"
        case .keyboardHide: return "keyboard.chevron.compact.down"
        case .returnKey: return "return"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .camera: return "camera"
        case .cameraFilled: return "camera.fill"
        case .photo: return "photo"
        case .photos: return "photo.on.rectangle"
        case .speakerMuted: return "speaker.slash"
        case .speakerQuiet: return "speaker.wave.1"
        case .closeCircleFilled: return "xmark.circle.fill"
        case .nosign: return "nosign"
        case .pause: return "pause"
        case .pauseCircle: return "pause.circle"
        case .play: return "play"
        case .playCircle: return "play.circle"
        case .playCircleFilled: return "play.circle.fill"
        case .stopCircle: return "stop.circle"
        case .stopCircleFilled: return "stop.circle.fill"
        case .clock: return "clock"
        case .timer: return "timer"
        case .infoCircleFilled: return "info.circle.fill"
        case .sun: return "sun.max"
        case .speedometer: return "speedometer"
        case .download: return "square.and.arrow.down"
        case .upload: return "tray.and.arrow.up"
        case .expand: return "arrow.up.left.and.arrow.down.right"
        case .collapse: return "arrow.down.right.and.arrow.up.left"
        case .closeCircle: return "xmark.circle"
        case .restore: return "arrow.counterclockwise"
        case .routeSplit: return "arrow.triangle.branch"
        case .viewport: return "aspectratio"
        case .rectangle: return "rectangle"
        case .rectangleStackBadgePlus: return "rectangle.stack.badge.plus"
        case .cloudUpload: return "icloud.and.arrow.up"
        case .cloudDownload: return "icloud.and.arrow.down"
        case .cloudSync: return "arrow.triangle.2.circlepath.icloud"
        case .docUpload: return "doc.badge.arrow.up"
        case .monitor: return "desktopcomputer"
        case .pencilLine: return "pencil.line"
        case .link: return "link"
        case .key: return "key.fill"
        case .lock: return "lock"
        case .lockFilled: return "lock.fill"
        case .chatQuestion: return "questionmark.bubble"
        case .questionCircle: return "questionmark.circle"
        case .dictation: return "waveform.and.mic"
        case .group: return "person.2"
        case .translate: return "character.bubble"
        case .map: return "map"
        case .palette: return "paintpalette"
        case .unlock: return "lock.open"
        case .paperclip: return "paperclip"
        case .plusCircle: return "plus.circle"
        case .arrowDown: return "arrow.down"
        case .trashSlash: return "trash.slash"
        case .command: return "command"
        case .pictureInPicture: return "pip"
        case .textBubble: return "text.bubble"
        case .folderShared: return "folder.badge.person.crop"
        case .percent: return "percent"
        case .scope: return "scope"
        case .person: return "person"
        case .personCropCircleFilled: return "person.crop.circle.fill"
        case .star: return "star"
        case .starFilled: return "star.fill"
        case .calendar: return "calendar"
        case .cube: return "cube"
        case .videoCamera: return "video"
        case .photoGenerate: return "photo.badge.plus"
        case .videoGenerate: return "video.badge.plus"
        case .navFiles: return "folder"
        case .navTerminal: return "terminal"
        case .navSkills: return "puzzlepiece.extension"
        case .navMcp: return "mcp"
        case .navBrowser: return "safari"
        case .navTools: return "wrench.and.screwdriver"
        case .navSubAgents: return "sparkles.rectangle.stack"
        case .navMemory: return "brain.head.profile"
        case .navProviders: return "server.rack"
        case .navUsage: return "chart.line.uptrend.xyaxis"
        case .navEnvironment: return "terminal.environment"
        case .navCloudSync: return "arrow.triangle.2.circlepath.icloud"
        case .navBackup: return "externaldrive.badge.timemachine"
        case .navStorage: return "externaldrive"
        case .navOpenBrowser: return "safari.open"
        }
    }

    #if canImport(UIKit)
    static func uiImage(for systemName: String, pointSize: CGFloat) -> UIImage? {
        PsycheGlyphCatalog.uiImage(forSystemName: systemName, pointSize: PsycheIconMetrics.side(pointSize))
    }

    func uiImage(pointSize: CGFloat = PsycheIconMetrics.menu) -> UIImage? {
        Self.uiImage(for: systemName, pointSize: pointSize)
    }
    #endif
}

#if canImport(UIKit)
/// The flat preview inside the app follows its appearance.
struct PsycheAppIconPreview: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .light, let light = UIImage(named: "AppIcon60x60") {
            Image(uiImage: light).resizable().scaledToFit()
        } else {
            PsycheImageResources.artwork("PsycheAppIconPreview", dark: colorScheme == .dark).resizable().scaledToFit()
        }
    }
}

/// A catalog glyph next to Dynamic Type text, sized with the same text style.
struct PsycheInlineIcon: View {
    let systemName: String
    @ScaledMetric private var size: CGFloat

    init(_ systemName: String, size: CGFloat = PsycheIconMetrics.inline, relativeTo style: Font.TextStyle = .body) {
        self.systemName = systemName
        _size = ScaledMetric(wrappedValue: PsycheIconMetrics.side(size), relativeTo: style)
    }

    var body: some View {
        PsycheIconView(systemName: systemName, scaledSize: size)
    }
}

struct PsycheIconView: View {
    private let assetName: String
    private let size: CGFloat

    init(_ icon: PsycheIcon, size: CGFloat? = nil) {
        self.init(systemName: icon.systemName, size: size)
    }

    init(systemName: String, size: CGFloat? = nil) {
        let side = size.map(PsycheIconMetrics.side) ?? PsycheIconMetrics.defaultSide(for: systemName)
        self.init(systemName: systemName, scaledSize: side)
    }

    fileprivate init(systemName: String, scaledSize: CGFloat) {
        self.assetName = PsycheGlyphCatalog.assetName(forSystemName: systemName)
        self.size = scaledSize
    }

    var body: some View {
        PsycheGlyphView(assetName: assetName, size: size)
    }
}

struct PsycheLabel<Title: View>: View {
    private let systemName: String
    private let iconSize: CGFloat?
    @ViewBuilder private let title: () -> Title
    @ScaledMetric(relativeTo: .body) private var defaultIconSize: CGFloat = PsycheIconMetrics.menu

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, icon: PsycheIcon, iconSize: CGFloat? = nil) where Title == Text {
        self.systemName = icon.systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = { Text(String(title)) }
    }

    init(_ titleKey: LocalizedStringKey, icon: PsycheIcon, iconSize: CGFloat? = nil) where Title == Text {
        self.systemName = icon.systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = { Text(titleKey) }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, systemName: String, iconSize: CGFloat? = nil) where Title == Text {
        self.systemName = systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = { Text(String(title)) }
    }

    init(_ titleKey: LocalizedStringKey, systemName: String, iconSize: CGFloat? = nil) where Title == Text {
        self.systemName = systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = { Text(titleKey) }
    }

    init(icon: PsycheIcon, iconSize: CGFloat? = nil, @ViewBuilder title: @escaping () -> Title) {
        self.systemName = icon.systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = title
    }

    init(systemName: String, iconSize: CGFloat? = nil, @ViewBuilder title: @escaping () -> Title) {
        self.systemName = systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = title
    }

    var body: some View {
        SwiftUI.Label {
            title()
        } icon: {
            PsycheIconView(systemName: systemName, scaledSize: iconSize ?? defaultIconSize)
        }
    }
}

#endif

/// File types have both a tintable template and an original-color counterpart.
enum PsycheFileTypeIcon: String, CaseIterable {
    case folder = "psyche_folder"
    case pdf = "psyche_file_pdf"
    case word = "psyche_file_doc"
    case doc = "psyche_file_text"
    case excel = "psyche_file_xls"
    case sheet = "psyche_file_spreadsheet"
    case ppt = "psyche_file_ppt"
    case slide = "psyche_file_key"
    case photo = "psyche_file_image"
    case code = "psyche_file_code"
    case archive = "psyche_file_zip"
    case audio = "psyche_file_audio"
    case video = "psyche_file_video"
    case generic = "psyche_file"

    var colorAssetName: String { rawValue + "_color" }

    static func forExtension(_ ext: String) -> PsycheFileTypeIcon {
        switch ext.lowercased() {
        case "pdf":
            return .pdf
        case "doc", "docx":
            return .word
        case "pages", "rtf", "rtfd", "txt", "md", "markdown", "log":
            return .doc
        case "xls", "xlsx":
            return .excel
        case "csv", "tsv", "numbers":
            return .sheet
        case "ppt", "pptx":
            return .ppt
        case "key":
            return .slide
        case "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "heic", "svg":
            return .photo
        case "swift", "m", "mm", "py", "js", "ts", "jsx", "tsx", "c", "cpp", "cc", "h", "hpp",
             "rs", "go", "java", "kt", "rb", "php", "sh", "bash", "zsh",
             "html", "htm", "css", "scss", "sql", "json", "yaml", "yml", "toml", "xml", "plist":
            return .code
        case "zip", "tar", "gz", "bz2", "xz", "7z", "rar":
            return .archive
        case "mp3", "m4a", "wav", "aac", "ogg", "flac":
            return .audio
        case "mp4", "mov", "m4v", "avi", "mkv", "webm":
            return .video
        default:
            return .generic
        }
    }

    static func forFileName(_ fileName: String, isDirectory: Bool = false) -> PsycheFileTypeIcon {
        if isDirectory { return .folder }
        return forExtension((fileName as NSString).pathExtension)
    }
}

#if canImport(UIKit)
struct PsycheFileTypeIconView: View {
    let icon: PsycheFileTypeIcon
    let size: CGFloat

    init(_ icon: PsycheFileTypeIcon, scaledSize: CGFloat) {
        self.icon = icon
        self.size = scaledSize
    }

    init(_ icon: PsycheFileTypeIcon, size: CGFloat = PsycheIconMetrics.file) {
        self.init(icon, scaledSize: PsycheIconMetrics.side(size))
    }

    init(fileName: String, isDirectory: Bool = false, size: CGFloat = PsycheIconMetrics.file) {
        self.init(.forFileName(fileName, isDirectory: isDirectory), size: size)
    }

    init(fileExtension: String, size: CGFloat = PsycheIconMetrics.file) {
        self.init(.forExtension(fileExtension), size: size)
    }

    var body: some View {
        PsycheGlyphView(assetName: icon.colorAssetName, size: size, renderingMode: .original)
    }
}
#endif
