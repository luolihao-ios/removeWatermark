import SwiftUI
import AuthenticationServices

struct AccountAuthSheet: View {
    @ObservedObject var model: VideoEditorModel
    @Environment(\.dismiss) private var dismiss

    enum AuthTab: String, CaseIterable, Identifiable {
        case signIn
        case register
        var id: String { rawValue }
    }

    @State private var tab: AuthTab = .register
    @State private var email = ""
    @State private var password = ""
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Header Card (CleanFrame native Teal aesthetic)
                    VStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [.teal, .indigo],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 64, height: 64)
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                        }

                        Text(L10n.tr("auth.header.title"))
                            .font(.title3.bold())
                            .multilineTextAlignment(.center)

                        Text(L10n.tr("auth.header.sub"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 8)

                    // Privacy & Sync Reassurance Card
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.title3)
                            .foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.tr("auth.privacy.title"))
                                .font(.subheadline.weight(.semibold))
                            Text(L10n.tr("auth.privacy.sub"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(.background, in: RoundedRectangle(cornerRadius: 14))

                    // Option 1: Sign in with Apple
                    SignInWithAppleButton(.continue) { request in
                        request.requestedScopes = [.fullName, .email]
                    } onCompletion: { result in
                        model.handleAppleSignInCompletion(result) {
                            dismiss()
                        }
                    }
                    .frame(height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    // Divider
                    HStack {
                        Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
                        Text(L10n.tr("auth.or_email"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
                    }

                    // Option 2: Email + Password Card
                    VStack(spacing: 14) {
                        Picker("", selection: $tab) {
                            Text(L10n.tr("auth.tab.register")).tag(AuthTab.register)
                            Text(L10n.tr("auth.tab.signin")).tag(AuthTab.signIn)
                        }
                        .pickerStyle(.segmented)
                        .disabled(model.isAuthenticating)

                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("auth.email.label"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextField("name@example.com", text: $email)
                                .textFieldStyle(.roundedBorder)
                                #if !os(macOS)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .textContentType(.emailAddress)
                                #endif
                                .autocorrectionDisabled()
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("auth.password.label"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            SecureField(L10n.tr("auth.password.placeholder"), text: $password)
                                .textFieldStyle(.roundedBorder)
                                #if !os(macOS)
                                .textContentType(tab == .register ? .newPassword : .password)
                                #endif
                        }

                        if let localError {
                            Text(localError)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if tab == .signIn {
                            Text(L10n.tr("auth.guest_switch_note"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Button {
                            submitEmailAuth()
                        } label: {
                            HStack(spacing: 8) {
                                if model.isAuthenticating {
                                    ProgressView().tint(.white)
                                } else {
                                    Text(tab == .register ? L10n.tr("auth.btn.register") : L10n.tr("auth.btn.signin"))
                                }
                            }
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.teal)
                        .disabled(model.isAuthenticating || email.trimmingCharacters(in: .whitespaces).isEmpty || password.count < 6)
                    }
                    .padding(16)
                    .background(.background, in: RoundedRectangle(cornerRadius: 16))
                }
                .padding()
            }
            .background(Color.platformGroupedBackground)
            .navigationTitle(L10n.tr("auth.nav.title"))
            .inlineNavigationTitleIfSupported()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button(L10n.tr("common.close")) { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 560)
        #endif
    }

    private func submitEmailAuth() {
        localError = nil
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanEmail.contains("@"), cleanEmail.contains(".") else {
            localError = L10n.tr("auth.err.invalid_email")
            return
        }
        guard password.count >= 6 else {
            localError = L10n.tr("auth.err.short_pwd")
            return
        }
        Task {
            let err: String?
            if tab == .register {
                err = await model.registerWithEmail(email: cleanEmail, password: password)
            } else {
                err = await model.loginWithEmail(email: cleanEmail, password: password)
            }
            if let err {
                localError = err
            } else {
                dismiss()
            }
        }
    }
}
