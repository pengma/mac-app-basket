import SwiftUI
import AppKit

struct PermissionGuideView: View {
    @ObservedObject var permManager: PermissionManager
    let onClose: () -> Void

    private var grantedCount: Int {
        [permManager.hasInputMonitoring, permManager.hasAccessibility, permManager.hasFullDiskAccess]
            .filter { $0 }
            .count
    }

    private var isZh: Bool {
        Locale.preferredLanguages.first?.hasPrefix("zh") == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Elevated Hero Header
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.24), Color.purple.opacity(0.16)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 62, height: 62)
                        .blur(radius: 8)

                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 56, height: 56)
                        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(L10n.permHeaderTitle)
                            .font(.system(size: 19, weight: .bold))
                            .foregroundColor(.primary)

                        Spacer(minLength: 4)

                        // Progress Pill
                        HStack(spacing: 4) {
                            Image(systemName: grantedCount == 3 ? "checkmark.seal.fill" : "shield.lefthalf.filled")
                                .font(.system(size: 11, weight: .semibold))
                            Text(isZh ? "\(grantedCount)/3 已就绪" : "\(grantedCount)/3 Ready")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(grantedCount == 3 ? Color.green.opacity(0.16) : Color.accentColor.opacity(0.14))
                        )
                        .foregroundColor(grantedCount == 3 ? .green : .accentColor)
                    }

                    Text(L10n.permHeaderSubtitle)
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 2)

            // Permission Cards
            VStack(spacing: 10) {
                permissionCard(
                    icon: "hand.pinch.fill",
                    gradient: [Color(red: 0.22, green: 0.56, blue: 1.0), Color(red: 0.14, green: 0.38, blue: 0.92)],
                    title: L10n.permInputMonitoring,
                    subtitle: L10n.permInputMonitoringDesc,
                    granted: permManager.hasInputMonitoring,
                    primaryTitle: permManager.hasInputMonitoring ? L10n.goToSettings : L10n.requestNow,
                    primaryProminent: !permManager.hasInputMonitoring,
                    primaryAction: {
                        permManager.requestInputMonitoring()
                    }
                )

                permissionCard(
                    icon: "accessibility",
                    gradient: [Color(red: 0.66, green: 0.32, blue: 0.96), Color(red: 0.46, green: 0.22, blue: 0.86)],
                    title: L10n.permAccessibility,
                    subtitle: L10n.permAccessibilityDesc,
                    granted: permManager.hasAccessibility,
                    primaryTitle: permManager.hasAccessibility ? L10n.goToSettings : L10n.requestNow,
                    primaryProminent: !permManager.hasAccessibility,
                    primaryAction: {
                        permManager.requestAccessibility()
                    }
                )

                permissionCard(
                    icon: "externaldrive.badge.checkmark",
                    gradient: [Color(red: 1.0, green: 0.58, blue: 0.18), Color(red: 0.92, green: 0.38, blue: 0.12)],
                    title: L10n.permAppManagement,
                    subtitle: isZh
                        ? "用于彻底清理第三方应用及残留缓存。macOS 安全策略不会自动添加应用，请点“前往设置”后点击左下角“+”选择 App Basket（或从访达直接拖入列表）。"
                        : "Required for deep clean uninstall. macOS does not auto-list apps here—click Open Settings, then click '+' to add App Basket (or drag it from Finder).",
                    granted: permManager.hasFullDiskAccess,
                    primaryTitle: L10n.goToSettings,
                    primaryProminent: false,
                    secondaryTitle: L10n.showInFinder,
                    secondaryAction: {
                        permManager.revealAppBundleInFinder()
                    },
                    primaryAction: {
                        permManager.openFullDiskAccessSettings()
                    }
                )

                permissionCard(
                    icon: "rectangle.and.hand.point.up.left.filled",
                    gradient: [Color(red: 0.16, green: 0.72, blue: 0.68), Color(red: 0.10, green: 0.54, blue: 0.58)],
                    title: L10n.permTrackpadTip,
                    subtitle: L10n.permTrackpadTipDesc,
                    granted: nil,
                    primaryTitle: L10n.openTrackpadSettings,
                    primaryProminent: false,
                    primaryAction: {
                        permManager.openTrackpadSettings()
                    }
                )
            }

            // Helpful notice for ad-hoc signature upgrades (explains why a blue toggle can still report ungranted)
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.accentColor.opacity(0.85))
                    .padding(.top, 1)
                Text(isZh
                     ? "升级提示：覆盖安装新版后，若系统设置中开关仍为开启但此处显示「未授权」，请在系统设置中先选中 App Basket 点「-」移除，再点「+」重新添加即可生效。"
                     : "Upgrade tip: After installing a new DMG build, if a toggle appears ON in System Settings while showing Not Granted here, remove App Basket with '-' and re-add it with '+'.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.16), lineWidth: 0.8)
                    )
            )

            // Footer Action Bar
            HStack {
                Button {
                    permManager.refresh()
                } label: {
                    Label(L10n.refreshStatus, systemImage: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .controlSize(.regular)

                Spacer()

                Button {
                    LayoutStore.shared.config.hasShownPermissionGuide = true
                    onClose()
                } label: {
                    Text(L10n.startUsing)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 10)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 22)
        .frame(width: 580)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            permManager.startPolling()
        }
        .onDisappear {
            permManager.stopPolling()
        }
    }

    private func permissionCard(
        icon: String,
        gradient: [Color],
        title: String,
        subtitle: String,
        granted: Bool?,
        primaryTitle: String,
        primaryProminent: Bool,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        primaryAction: @escaping () -> Void
    ) -> some View {
        let isGranted = (granted == true)

        return HStack(spacing: 14) {
            // Gradient Squircle Icon Badge
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: gradient,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 38, height: 38)
                    .shadow(color: gradient.first?.opacity(0.28) ?? .clear, radius: 5, y: 2)

                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.primary)

                    if let granted {
                        HStack(spacing: 3) {
                            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .font(.system(size: 10))
                            Text(granted ? L10n.granted : L10n.notGranted)
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill((granted ? Color.green : Color.orange).opacity(0.14))
                        )
                        .foregroundColor(granted ? .green : .orange)
                    }
                }

                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 5) {
                if primaryProminent {
                    Button(primaryTitle, action: primaryAction)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                } else {
                    Button(primaryTitle, action: primaryAction)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                        .controlSize(.mini)
                        .buttonStyle(.link)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(
                            isGranted ? Color.green.opacity(0.32) : Color.primary.opacity(0.08),
                            lineWidth: isGranted ? 1.1 : 0.9
                        )
                )
                .shadow(color: .black.opacity(0.045), radius: 5, y: 2)
        )
    }
}
