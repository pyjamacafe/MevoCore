import AppKit
import MevoCoreKit
import SwiftUI

struct UpdateSheetView: View {
    @Bindable var viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.headline)
                    Text("Installed version: v\(AppVersionInfo.currentVersion.description)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let release = viewModel.availableUpdateRelease {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Release Notes (\(release.tagName))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ScrollView {
                        Text(release.body?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                             ? release.body!
                             : "New GitHub Release \(release.tagName) is ready to install.")
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(height: 150)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            } else if let msg = viewModel.updateStatusMessage {
                Text(msg)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }

            if let updateError = viewModel.updateErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(updateError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if viewModel.isInstallingUpdate {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Downloading, verifying, and installing update…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Button("Open GitHub Releases") {
                    let url = viewModel.availableUpdateRelease?.htmlURL ?? AppVersionInfo.releasesPageURL
                    NSWorkspace.shared.open(url)
                }
                .controlSize(.regular)

                Spacer()

                if let release = viewModel.availableUpdateRelease {
                    Button("Later") {
                        dismiss()
                    }
                    Button("Download & Install") {
                        Task { await viewModel.installUpdate(release) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isInstallingUpdate || release.installableAppAsset == nil)
                } else {
                    Button("Check Again") {
                        Task { await viewModel.checkForUpdates(userInitiated: true) }
                    }
                    .disabled(viewModel.isCheckingUpdates)

                    Button("Done") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var titleText: String {
        if let release = viewModel.availableUpdateRelease {
            return "Update Available — \(release.tagName)"
        }
        if viewModel.isCheckingUpdates {
            return "Checking for Updates…"
        }
        return "Software Update"
    }
}

struct SettingsView: View {
    @Bindable var viewModel: CameraViewModel

    var body: some View {
        Form {
            Section("Menu Bar & Background Behavior") {
                Toggle("Show Menu Bar Icon", isOn: $viewModel.showMenuBarIcon)
                Text("When enabled, closing the main control window keeps Mevo Core Control running quietly in the menu bar without a Dock icon. Pausing the window also stops video preview to save CPU.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Software Updates (GitHub Releases)") {
                Toggle("Automatically check for updates on launch", isOn: $viewModel.checkUpdatesOnLaunch)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Current version: v\(AppVersionInfo.currentVersion.description)")
                            .font(.subheadline)
                        Text("Repository: \(AppVersionInfo.repositoryOwner)/\(AppVersionInfo.repositoryName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check Now…") {
                        Task {
                            await viewModel.checkForUpdates(userInitiated: true)
                            viewModel.showUpdateSheet = true
                        }
                    }
                    .disabled(viewModel.isCheckingUpdates)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 260)
    }
}
