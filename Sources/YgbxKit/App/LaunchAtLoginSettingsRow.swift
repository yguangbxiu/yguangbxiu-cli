import AppKit
import SwiftUI

/// Settings → General → Startup → `launch-at-login`. The switch mirrors the
/// system Login Items entry directly (`SMAppService.mainApp`); no copy is
/// stored in settings.json, so System Settings stays the source of truth.
struct LaunchAtLoginSettingsRow: View {
    @State private var controller = LaunchAtLoginController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(label: "launch-at-login") {
                Toggle("", isOn: Binding(
                    get: { controller.isEnabled },
                    set: { controller.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!controller.canManage)
            }
            caption
        }
        .onAppear { controller.refresh() }
        // Returning from System Settings → Login Items must show the change
        // without reopening the Settings window.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refresh()
        }
    }

    @ViewBuilder
    private var caption: some View {
        if let description = controller.lastErrorDescription {
            captionText(
                String.localizedStringWithFormat(
                    String(localized: "Couldn't update launch at login: %@", bundle: .ygbxResources),
                    description
                ),
                color: Theme.activityFailure
            )
            .padding(.horizontal, 28)
            .padding(.top, 6)
            .padding(.bottom, 10)
        } else if !controller.canManage {
            SettingsCaption("Only the packaged app can start at login.")
        } else if controller.requiresApproval {
            HStack(spacing: 12) {
                captionText(
                    String(localized: "Turned off in System Settings → Login Items.", bundle: .ygbxResources),
                    color: Theme.chromeMuted
                )
                BracketButton("Open Login Items", action: { controller.openLoginItemsSettings() })
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28)
            .padding(.top, 6)
            .padding(.bottom, 10)
        } else {
            SettingsCaption(String.localizedStringWithFormat(
                String(localized: "Starts %@ automatically after you log in to macOS.", bundle: .ygbxResources),
                YgbxApp.name
            ))
        }
    }

    private func captionText(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(Theme.mono(11))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
