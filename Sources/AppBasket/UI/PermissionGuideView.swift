import SwiftUI
import AppKit

struct PermissionGuideView: View {
    @ObservedObject var permManager: PermissionManager
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.permHeaderTitle)
                        .font(.system(size: 18, weight: .semibold))
                    Text(L10n.permHeaderSubtitle)
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Permission Cards
            VStack(spacing: 10) {
                permissionRow(
                    icon: "hand.pinch.fill",
                    iconColor: .blue,
                    title: L10n.permInputMonitoring,
                    subtitle: L10n.permInputMonitoringDesc,
                    granted: permManager.hasInputMonitoring,
                    buttonTitle: permManager.hasInputMonitoring ? L10n.goToSettings : L10n.requestNow,
                    action: {
                        permManager.requestInputMonitoring()
                    }
                )

                permissionRow(
                    icon: "accessibility",
                    iconColor: .purple,
                    title: L10n.permAccessibility,
                    subtitle: L10n.permAccessibilityDesc,
                    granted: permManager.hasAccessibility,
                    buttonTitle: permManager.hasAccessibility ? L10n.goToSettings : L10n.requestNow,
                    action: {
                        permManager.requestAccessibility()
                    }
                )

                permissionRow(
                    icon: "externaldrive.badge.checkmark",
                    iconColor: .orange,
                    title: L10n.permAppManagement,
                    subtitle: L10n.permAppManagementDesc,
                    granted: permManager.hasFullDiskAccess,
                    buttonTitle: L10n.goToSettings,
                    secondaryButtonTitle: L10n.showInFinder,
                    secondaryAction: {
                        permManager.revealAppBundleInFinder()
                    },
                    action: {
                        permManager.openFullDiskAccessSettings()
                    }
                )

                permissionRow(
                    icon: "rectangle.and.hand.point.up.left.filled",
                    iconColor: .teal,
                    title: L10n.permTrackpadTip,
                    subtitle: L10n.permTrackpadTipDesc,
                    granted: nil,
                    buttonTitle: L10n.openTrackpadSettings,
                    action: {
                        permManager.openTrackpadSettings()
                    }
                )
            }

            HStack {
                Button(L10n.refreshStatus) {
                    permManager.refresh()
                }
                Spacer()
                Button(L10n.startUsing) {
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 22)
        .frame(width: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            permManager.startPolling()
        }
        .onDisappear {
            permManager.stopPolling()
        }
    }

    private func permissionRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String,
        granted: Bool?,
        buttonTitle: String,
        secondaryButtonTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundColor(iconColor)
                .frame(width: 34, height: 34)
                .background(iconColor.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                    if let granted {
                        Text(granted ? L10n.granted : L10n.notGranted)
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((granted ? Color.green : Color.orange).opacity(0.16))
                            .foregroundColor(granted ? .green : .orange)
                            .clipShape(Capsule())
                    }
                }
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 5) {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
                if let secondaryButtonTitle, let secondaryAction {
                    Button(secondaryButtonTitle, action: secondaryAction)
                        .controlSize(.mini)
                        .buttonStyle(.link)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
        )
    }
}
