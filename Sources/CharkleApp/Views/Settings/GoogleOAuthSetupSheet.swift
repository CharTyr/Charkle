import CharkleCore
import SwiftUI

/// Guided Google Drive OAuth desktop-client credential setup sheet.
/// Supports one-click local `gdirect` import, `client_secret.json` file import, or manual Client ID/Secret entry.
public struct GoogleOAuthSetupSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let syncAndAI: SyncAndAIStore
    public let autoSignInAfterSave: Bool
    public let onCompleted: () -> Void

    @State private var clientIDInput: String = ""
    @State private var clientSecretInput: String = ""

    public init(
        syncAndAI: SyncAndAIStore,
        autoSignInAfterSave: Bool = true,
        onCompleted: @escaping () -> Void = {}
    ) {
        self.syncAndAI = syncAndAI
        self.autoSignInAfterSave = autoSignInAfterSave
        self.onCompleted = onCompleted
    }

    public var body: some View {
        let hasGDirect = syncAndAI.gdirectSnapshot.cliPath != nil

        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "person.badge.key.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.primary)
                Text("Google OAuth 凭据")
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                Spacer()
                Link(destination: SettingsHelpers.gdirectTutorialURL) {
                    HStack(spacing: 4) {
                        Text("配置教程")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(CharkleTheme.text(.caption, weight: .medium))
                }
            }

            SettingsSheetFeedbackBanner(syncAndAI: syncAndAI)

            HStack(spacing: 8) {
                if hasGDirect {
                    Button {
                        Task {
                            let ok = await syncAndAI.importGoogleOAuthFromGDirect()
                            if ok {
                                dismiss()
                                onCompleted()
                                if autoSignInAfterSave {
                                    _ = await syncAndAI.signInGoogleDrive()
                                }
                            }
                        }
                    } label: {
                        Label("导入 gdirect 凭据", systemImage: "arrow.down.doc.fill")
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .disabled(syncAndAI.isBusy)
                }

                Button {
                    SettingsHelpers.presentOAuthSecretImporter(
                        syncAndAI: syncAndAI,
                        autoSignInAfterImport: autoSignInAfterSave
                    ) {
                        dismiss()
                        onCompleted()
                    }
                } label: {
                    Label("导入 JSON…", systemImage: "doc.badge.plus")
                }
                .buttonStyle(SettingsSecondaryButtonStyle())

                Spacer()
            }

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Client ID")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("xxxx.apps.googleusercontent.com", text: $clientIDInput)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Client Secret")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                    SecureField("GOCSPX-…", text: $clientSecretInput)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                Button("取消") {
                    dismiss()
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(autoSignInAfterSave ? "保存并登录" : "保存") {
                    let cid = clientIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let secret = clientSecretInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        let saved = await syncAndAI.saveGoogleOAuthClientConfig(clientID: cid, clientSecret: secret)
                        if saved {
                            dismiss()
                            onCompleted()
                            if autoSignInAfterSave {
                                _ = await syncAndAI.signInGoogleDrive()
                            }
                        }
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(clientIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || syncAndAI.isBusy)
            }
        }
        .padding(22)
        .frame(width: 520)
        .onAppear {
            syncAndAI.errorMessage = nil
            syncAndAI.statusMessage = nil
        }
    }
}
