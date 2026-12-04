import Foundation

enum L10n {
    static var isChinese: Bool {
        let lang = Locale.preferredLanguages.first?.lowercased() ?? "en"
        return lang.hasPrefix("zh")
    }

    static func t(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }

    // Menu Bar & App
    static var openAppBasket: String { t("打开 App Basket", "Open App Basket") }
    static var settings: String { t("设置", "Settings") }
    static var settingsMenu: String { t("设置...", "Settings...") }
    static var permissionsGuide: String { t("权限与手势引导...", "Permissions & Setup...") }
    static var rescanApps: String { t("重新扫描应用", "Rescan Applications") }
    static var restart: String { t("重启", "Restart") }
    static var quit: String { t("退出", "Quit") }
    static var quitAppBasket: String { t("退出 App Basket", "Quit App Basket") }
    static var settingsTitle: String { t("App Basket 设置", "App Basket Settings") }
    static var permissionsTitle: String { t("App Basket 权限引导", "App Basket Setup & Permissions") }

    // Search & Top ... Menu
    static var searchPlaceholder: String { t("搜索应用", "Search Apps") }
    static var noMatchingApps: String { t("未找到匹配的应用", "No matching applications") }
    static var done: String { t("完成", "Done") }
    static var cancel: String { t("取消", "Cancel") }
    static var confirm: String { t("确定", "Confirm") }
    static var save: String { t("保存", "Save") }
    static var utilitiesFolder: String { t("实用工具", "Utilities") }
    static var otherFolder: String { t("其他", "Other") }
    static var gamesFolder: String { t("游戏", "Games") }
    static var newFolder: String { t("新建文件夹", "New Folder") }
    static var newFolderEllipsis: String { t("新建文件夹...", "New Folder...") }
    static var folderNamePlaceholder: String { t("文件夹名称", "Folder Name") }
    static var renameFolderTitle: String { t("重命名文件夹", "Rename Folder") }
    static var mergeToFolder: String { t("合并为文件夹", "Merge into Folder") }
    static var createFolderHint: String { t("输入自定义文件夹名称后，所选应用将合并至该文件夹。", "Enter a custom folder name to group the selected apps.") }

    // Smart Uninstaller
    static var uninstallCatApp: String { t("应用文件", "Application") }
    static var uninstallCatSupport: String { t("支持文件", "Support Files") }
    static var uninstallCatCache: String { t("缓存", "Caches") }
    static var selectAll: String { t("全部", "All") }
    static var scanningRelatedFiles: String { t("正在扫描关联的支持文件与缓存...", "Scanning related support & cache files...") }
    static var fullDiskAccessBanner: String {
        t("开启「完全磁盘访问权限」并重启 App Basket 后，可完整扫描并清理所有关联缓存与支持文件。",
          "Grant Full Disk Access and restart App Basket to scan and remove all related support & cache files.")
    }
    static var fullDiskAccessRequiredTitle: String { t("需要完全磁盘访问权限", "Full Disk Access Required") }
    static var fullDiskAccessRequiredMessage: String {
        t("请在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中勾选 App Basket，开启后重启 App Basket 即可生效并彻底清理应用及残留文件。",
          "Enable App Basket in System Settings → Privacy & Security → Full Disk Access, then restart App Basket for it to take effect.")
    }
    static var restartToApply: String { t("重启 App Basket 生效", "Restart App Basket") }
    static var continueAnyway: String { t("仍继续卸载", "Continue Anyway") }

    static var sortBy: String { t("排序方式", "Sort By") }
    static var sortCustom: String { t("自定义", "Custom") }
    static var sortName: String { t("名称", "Name") }
    static var sortNameAsc: String { t("名称 (A → Z)", "Name (A → Z)") }
    static var sortNameDesc: String { t("名称 (Z → A)", "Name (Z → A)") }
    static var sortDateAdded: String { t("添加日期", "Date Added") }
    static var sortDateNewest: String { t("从新到旧", "Newest First") }
    static var sortDateOldest: String { t("从旧到新", "Oldest First") }
    static var sortLastUsed: String { t("上次使用", "Last Used") }
    static var sortLastUsedRecent: String { t("最近优先", "Most Recent") }
    static var sortLastUsedOldest: String { t("最早优先", "Least Recent") }
    static var sortMostUsed: String { t("使用频次", "Usage Frequency") }
    static var sortMostUsedHigh: String { t("高到低", "Most Frequent") }
    static var sortMostUsedLow: String { t("低到高", "Least Frequent") }

    static var displayMode: String { t("显示模式", "Display Mode") }
    static var displayFullscreen: String { t("全屏", "Fullscreen") }
    static var displayWindow: String { t("窗口", "Window") }

    static var browseStyle: String { t("浏览样式", "Browse Style") }
    static var browsePaged: String { t("分页", "Paged") }
    static var browseScroll: String { t("滚动", "Scroll") }

    static var tidyLayout: String { t("整理布局", "Tidy Layout") }

    // Context Menu
    static var open: String { t("打开", "Open") }
    static var showInFinder: String { t("在访达中显示", "Show in Finder") }
    static var addToDock: String { t("添加到程序坞", "Add to Dock") }
    static var moveTo: String { t("移动到", "Move to") }
    static var hide: String { t("隐藏", "Hide") }
    static var getInfo: String { t("显示简介", "Get Info") }
    static var rename: String { t("重命名", "Rename") }
    static var uninstall: String { t("卸载", "Uninstall") }
    static var removeFromFolder: String { t("移出文件夹", "Remove from Folder") }
    static var newPage: String { t("新建页", "New Page") }

    static func pageTitle(_ number: Int) -> String {
        isChinese ? "第 \(number) 页" : "Page \(number)"
    }

    // Rename & Uninstall Modals
    static var renameAppTitle: String { t("重命名应用", "Rename Application") }
    static var renameAppHint: String { t("仅修改在 App Basket 中显示的名称，不会影响系统原应用。", "Only changes the display name inside App Basket.") }
    static var restoreDefaultName: String { t("恢复默认名称", "Restore Default") }

    static func uninstallConfirmTitle(_ name: String) -> String {
        isChinese ? "确定要卸载“\(name)”吗？" : "Uninstall \"\(name)\"?"
    }
    static var uninstallConfirmMessage: String {
        t("该应用将被移到废纸篓，你可以在废纸篓中随时恢复。", "This application will be moved to the Trash. You can restore it from the Trash later.")
    }
    static var moveToTrash: String { t("移到废纸篓", "Move to Trash") }

    static var uninstallPermissionTitle: String { t("需要系统权限才能卸载应用", "Permission Required to Uninstall") }
    static var uninstallPermissionMessage: String {
        t("macOS 阻止了移除该应用。请在“系统设置 → 隐私与安全性 → App 管理”中允许 App Basket 修改或删除应用，然后重试。",
          "macOS blocked removing this app. Please allow App Basket in System Settings → Privacy & Security → App Management, then try again.")
    }
    static var openAppManagementSettings: String { t("打开 App 管理权限", "Open App Management") }
    static var openFullDiskAccess: String { t("打开完全磁盘访问权限", "Open Full Disk Access") }

    // Settings Tabs
    static var tabGeneral: String { t("通用", "General") }
    static var tabAppearance: String { t("界面", "Appearance") }
    static var tabApps: String { t("Apps", "Apps") }
    static var tabAdvanced: String { t("高级", "Advanced") }
    static var tabAbout: String { t("关于", "About") }

    // Settings
    static var sectionStartup: String { t("启动", "Startup") }
    static var sectionAppearance: String { t("外观", "Appearance") }
    static var sectionGestureShortcut: String { t("触控板手势与快捷键", "Trackpad Gesture & Shortcut") }
    static var enablePinchToggle: String { t("启用四指/五指捏合呼出", "Enable 4/5-Finger Pinch Gesture") }
    static var trackpadGesture: String { t("触控板", "Trackpad") }
    static var trackpadOff: String { t("关", "Off") }
    static var trackpadFourOrFive: String { t("四指或五指捏合", "4 or 5-Finger Pinch") }
    static var trackpadSystemDefault: String { t("系统默认", "System Default") }
    static var trackpadThree: String { t("三指捏合", "3-Finger Pinch") }
    static var trackpadFive: String { t("五指捏合", "5-Finger Pinch") }
    static var pinchSensitivity: String { t("捏合灵敏度", "Pinch Sensitivity") }
    static var sensHigh: String { t("高", "High") }
    static var sensMedium: String { t("适中", "Medium") }
    static var sensLow: String { t("低", "Low") }
    static var pinchHint: String {
        t("用拇指与其余三指（或四指）在触控板上向内捏合即可呼出或关闭 App Basket。",
          "Pinch inward with your thumb and three or four fingers on the trackpad to toggle App Basket.")
    }
    static var globalShortcut: String { t("快捷键", "Shortcut") }
    static var shortcutNone: String { t("关闭", "Off") }

    static var hotCorner: String { t("触发角", "Hot Corner") }
    static var cornerOff: String { t("关", "Off") }
    static var cornerTopLeft: String { t("左上角", "Top Left") }
    static var cornerTopRight: String { t("右上角", "Top Right") }
    static var cornerBottomLeft: String { t("左下角", "Bottom Left") }
    static var cornerBottomRight: String { t("右下角", "Bottom Right") }

    static var menuBarIcon: String { t("菜单栏图标", "Menu Bar Icon") }
    static var menuBarGrid: String { t("网格图标", "Grid Icon") }
    static var menuBarBasket: String { t("篮子图标", "Basket Icon") }
    static var menuBarHidden: String { t("隐藏", "Hidden") }

    static var dockMenu: String { t("程序坞菜单", "Dock Menu") }
    static var dockMenuAllApps: String { t("所有 App", "All Apps") }
    static var dockMenuSystemDefault: String { t("仅系统默认", "System Default") }

    static var sectionGridAppearance: String { t("网格与显示", "Grid & Display") }
    static var gridDensity: String { t("网格密度", "Grid Density") }
    static var densitySpacious: String { t("宽松 (6 × 4)", "Spacious (6 × 4)") }
    static var densityClassic: String { t("经典 (7 × 5)", "Classic (7 × 5)") }
    static var densityCompact: String { t("紧凑 (8 × 5)", "Compact (8 × 5)") }
    static var showDockIcon: String { t("在程序坞 (Dock) 中显示图标", "Show Icon in Dock") }

    static var sectionPermissions: String { t("权限状态", "Permissions") }
    static var openPermissionGuideBtn: String { t("打开权限引导...", "Open Permission Guide...") }
    static var granted: String { t("已授权", "Granted") }
    static var notGranted: String { t("未授权", "Not Granted") }

    static var sectionHiddenApps: String { t("已隐藏的应用", "Hidden Applications") }
    static var noHiddenApps: String { t("当前没有已隐藏的应用", "No hidden applications") }
    static var unhide: String { t("取消隐藏", "Unhide") }
    static var unhideAll: String { t("全部取消隐藏", "Unhide All") }

    static var sectionSystem: String { t("应用与布局管理", "Apps & Layout") }
    static var launchAtLogin: String { t("开机自启动", "Launch at Login") }
    static var resetDefaultLayout: String { t("恢复默认布局", "Reset Default Layout") }
    static var statusUpdatedApps: String { t("已更新应用列表", "Application list updated") }
    static var statusTidiedLayout: String { t("已整理布局", "Layout tidied") }
    static var statusResetLayout: String { t("已恢复默认排序与文件夹", "Default layout restored") }
    static var statusLoginItemNote: String { t("请将 App Basket 移至“应用程序”文件夹后再开启开机自启", "Move App Basket to /Applications to enable Launch at Login") }

    static var aboutSubtitle: String {
        t("免费、轻量、原生的 macOS 启动台替代应用，支持四指捏合、液态玻璃与程序坞快捷菜单。",
          "Free, lightweight, native macOS Launchpad alternative with trackpad pinch gestures, Liquid Glass, and Dock quick menu.")
    }
    static var openDataFolder: String { t("打开配置目录", "Open Config Folder") }

    // Permission Guide Window
    static var permHeaderTitle: String { t("配置权限以获得完整体验", "Set Up Permissions for Best Experience") }
    static var permHeaderSubtitle: String {
        t("开启以下系统权限后，可流畅使用四指捏合触控板手势及应用卸载功能。",
          "Grant these macOS permissions to enable trackpad pinch gestures and one-click app uninstallation.")
    }
    static var permInputMonitoring: String { t("输入监控（必需：触控板捏合手势）", "Input Monitoring (For Trackpad Pinch)") }
    static var permInputMonitoringDesc: String {
        t("允许识别四指/五指捏合手势。若列表中未自动出现 App Basket，请点击左下角“+”选择应用程序中的 App Basket。",
          "Allows 4/5-finger pinch gestures. If App Basket isn't listed, click '+' and select it from Applications.")
    }
    static var permAccessibility: String { t("辅助功能（推荐：程序坞右键图标菜单）", "Accessibility (Dock Menu Icons & Reliability)") }
    static var permAccessibilityDesc: String {
        t("开启后，右键点击程序坞 App Basket 可显示带完整应用图标的菜单，并提升全局交互稳定性。",
          "Enables crisp app icons in the Dock right-click menu and improves gesture reliability.")
    }
    static var permAppManagement: String { t("完全磁盘访问权限（可选：彻底卸载应用）", "Full Disk Access (For Clean Uninstall)") }
    static var permAppManagementDesc: String {
        t("用于彻底清理第三方应用及关联缓存文件。点击“前往设置”后勾选或点“+”添加 App Basket，重启生效。",
          "Allows thoroughly removing apps & related caches. Enable or click '+' to add App Basket, then restart.")
    }
    static var permTrackpadTip: String { t("触控板手势冲突提示", "Trackpad Gesture Tip") }
    static var permTrackpadTipDesc: String {
        t("如果系统自带的“启动台”捏合手势仍开启，建议在“系统设置 → 触控板 → 更多手势”中关闭以免冲突。",
          "If macOS's built-in Launchpad pinch gesture is enabled, disable it in Trackpad → More Gestures to avoid conflicts.")
    }
    static var goToSettings: String { t("前往设置", "Open Settings") }
    static var requestNow: String { t("立即授权", "Request") }
    static var openTrackpadSettings: String { t("触控板设置", "Trackpad Settings") }
    static var refreshStatus: String { t("刷新状态", "Refresh") }
    static var startUsing: String { t("开始使用", "Start Using") }
}
