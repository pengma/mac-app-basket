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
    static var settings: String { t("设置...", "Settings...") }
    static var permissionsGuide: String { t("权限与手势引导...", "Permissions & Setup...") }
    static var rescanApps: String { t("重新扫描应用", "Rescan Applications") }
    static var quitAppBasket: String { t("退出 App Basket", "Quit App Basket") }
    static var settingsTitle: String { t("App Basket 设置", "App Basket Settings") }
    static var permissionsTitle: String { t("App Basket 权限引导", "App Basket Setup & Permissions") }

    // Search & Grid
    static var searchPlaceholder: String { t("搜索", "Search") }
    static var noMatchingApps: String { t("未找到匹配的应用", "No matching applications") }
    static var done: String { t("完成", "Done") }
    static var cancel: String { t("取消", "Cancel") }
    static var confirm: String { t("确定", "Confirm") }
    static var save: String { t("保存", "Save") }
    static var utilitiesFolder: String { t("实用工具", "Utilities") }
    static var newFolder: String { t("新建文件夹", "New Folder") }
    static var folderNamePlaceholder: String { t("文件夹名称", "Folder Name") }

    // Context Menu (matching screenshot, without PRO badges)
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

    // Settings
    static var sectionGestureShortcut: String { t("触控板手势与快捷键", "Trackpad Gesture & Shortcut") }
    static var enablePinchToggle: String { t("启用四指/五指捏合呼出", "Enable 4/5-Finger Pinch Gesture") }
    static var pinchSensitivity: String { t("捏合灵敏度", "Pinch Sensitivity") }
    static var sensHigh: String { t("高", "High") }
    static var sensMedium: String { t("适中", "Medium") }
    static var sensLow: String { t("低", "Low") }
    static var pinchHint: String {
        t("用拇指与其余三指（或四指）在触控板上向内捏合即可呼出或关闭 App Basket。",
          "Pinch inward with your thumb and three or four fingers on the trackpad to toggle App Basket.")
    }
    static var globalShortcut: String { t("全局快捷键", "Global Shortcut") }
    static var shortcutNone: String { t("关闭快捷键", "Disabled") }

    static var sectionGridAppearance: String { t("网格与外观", "Grid & Appearance") }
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

    static var sectionSystem: String { t("系统与应用管理", "System & Layout") }
    static var launchAtLogin: String { t("开机自动启动", "Launch at Login") }
    static var resetDefaultLayout: String { t("恢复默认布局", "Reset Default Layout") }
    static var statusUpdatedApps: String { t("已更新应用列表", "Application list updated") }
    static var statusResetLayout: String { t("已恢复默认排序与文件夹", "Default layout restored") }
    static var statusLoginItemNote: String { t("请将 App Basket 移至“应用程序”文件夹后再开启开机自启", "Move App Basket to /Applications to enable Launch at Login") }

    // Permission Guide Window
    static var permHeaderTitle: String { t("配置权限以获得完整体验", "Set Up Permissions for Best Experience") }
    static var permHeaderSubtitle: String {
        t("开启以下系统权限后，可流畅使用四指捏合触控板手势及应用卸载功能。",
          "Grant these macOS permissions to enable trackpad pinch gestures and one-click app uninstallation.")
    }
    static var permInputMonitoring: String { t("输入监控（必需：触控板捏合手势）", "Input Monitoring (For Trackpad Pinch)") }
    static var permInputMonitoringDesc: String {
        t("允许 App Basket 在后台识别四指/五指捏合手势，不收集任何键盘输入。",
          "Allows detecting 4/5-finger trackpad pinch gestures in the background.")
    }
    static var permAccessibility: String { t("辅助功能（可选：增强手势稳定性）", "Accessibility (Optional)") }
    static var permAccessibilityDesc: String {
        t("部分 macOS 版本中可提升全局交互与手势响应稳定性。",
          "Improves gesture and window interaction reliability on certain macOS versions.")
    }
    static var permAppManagement: String { t("App 管理（可选：卸载应用）", "App Management (For Uninstalling Apps)") }
    static var permAppManagementDesc: String {
        t("允许将用户安装的第三方应用移至废纸篓。",
          "Allows moving user-installed apps to the Trash directly from App Basket.")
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
