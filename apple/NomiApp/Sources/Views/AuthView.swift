import AuthenticationServices
import SwiftUI
import NomiCore

struct AuthView: View {
    @Bindable var state: NomiAppState
    @Environment(\.colorScheme) private var colorScheme

    enum Mode: String, CaseIterable, Identifiable {
        case login = "登录"
        case register = "注册"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .login
    @State private var identifier: String = ""
    @State private var email: String = ""
    @State private var username: String = ""
    @State private var displayName: String = ""
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var localValidationError: String?

    var body: some View {
        ZStack {
            NomiTheme.canvas.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 24) {
                    Spacer(minLength: 28)

                    // Brand header
                    VStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(NomiTheme.accentSoft)
                                .frame(width: 64, height: 64)
                            Image(systemName: "sparkles")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(NomiTheme.accent)
                        }

                        Text("Nomi")
                            .font(.system(size: 32, weight: .semibold, design: .serif))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("一个账号，在 Mac 与 iPhone 之间同步你的记忆、日程与对话")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }

                    // Card container
                    VStack(spacing: 18) {
                        Picker("模式", selection: $mode) {
                            ForEach(Mode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .onChange(of: mode) { _, _ in
                            localValidationError = nil
                            state.authError = nil
                        }

                        VStack(spacing: 12) {
                            if mode == .login {
                                fieldBox(
                                    icon: "person",
                                    placeholder: "邮箱或用户名",
                                    text: $identifier,
                                    isSecure: false
                                )
                            } else {
                                fieldBox(
                                    icon: "envelope",
                                    placeholder: "邮箱（与用户名至少填一项）",
                                    text: $email,
                                    isSecure: false,
                                    isEmail: true
                                )
                                fieldBox(
                                    icon: "at",
                                    placeholder: "用户名（3-32 位字母/数字，可选）",
                                    text: $username,
                                    isSecure: false
                                )
                                fieldBox(
                                    icon: "face.smiling",
                                    placeholder: "称呼 / 昵称（可选）",
                                    text: $displayName,
                                    isSecure: false
                                )
                            }

                            fieldBox(
                                icon: "lock",
                                placeholder: mode == .login ? "密码" : "设置密码（至少 6 位）",
                                text: $password,
                                isSecure: true
                            )

                            if mode == .register {
                                fieldBox(
                                    icon: "lock.rotation",
                                    placeholder: "确认密码",
                                    text: $confirmPassword,
                                    isSecure: true
                                )
                            }
                        }

                        if let err = localValidationError ?? state.authError, !err.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundStyle(Color.red)
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(Color.red)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(10)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        Button {
                            Task { await submitForm() }
                        } label: {
                            HStack(spacing: 8) {
                                if state.isAuthenticating {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(.white)
                                }
                                Text(mode == .login ? "登录" : "创建账号并登录")
                                    .font(.headline)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(NomiTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isAuthenticating)

                        // Divider
                        HStack(spacing: 12) {
                            Rectangle()
                                .fill(NomiTheme.hairline)
                                .frame(height: 1)
                            Text("或")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                            Rectangle()
                                .fill(NomiTheme.hairline)
                                .frame(height: 1)
                        }
                        .padding(.vertical, 2)

                        // Sign in with Apple
                        SignInWithAppleButton(.continue) { request in
                            request.requestedScopes = [.fullName, .email]
                        } onCompletion: { result in
                            handleAppleResult(result)
                        }
                        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                        .frame(height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .disabled(state.isAuthenticating)
                    }
                    .padding(22)
                    .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 1)
                    )
                    .frame(maxWidth: 400)

                    Spacer(minLength: 32)
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func fieldBox(
        icon: String,
        placeholder: String,
        text: Binding<String>,
        isSecure: Bool,
        isEmail: Bool = false
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(NomiTheme.inkSecondary)
                .frame(width: 18)

            if isSecure {
                SecureField(placeholder, text: text)
                    .textFieldStyle(.plain)
            } else {
                TextField(placeholder, text: text)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(isEmail ? .emailAddress : .default)
                    #endif
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.75)
        )
    }

    private func submitForm() async {
        localValidationError = nil
        state.authError = nil

        if mode == .login {
            let cleanID = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty else {
                localValidationError = "请输入邮箱或用户名"
                return
            }
            guard !password.isEmpty else {
                localValidationError = "请输入密码"
                return
            }
            await state.login(identifier: cleanID, password: password)
        } else {
            let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanEmail.isEmpty || !cleanUser.isEmpty else {
                localValidationError = "请至少填写邮箱或用户名"
                return
            }
            guard password.count >= 6 else {
                localValidationError = "密码长度至少需要 6 位"
                return
            }
            guard password == confirmPassword else {
                localValidationError = "两次输入的密码不一致"
                return
            }
            await state.register(
                email: cleanEmail.isEmpty ? nil : cleanEmail,
                username: cleanUser.isEmpty ? nil : cleanUser,
                password: password,
                displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    private func handleAppleResult(_ result: Result<ASAuthorization, Error>) {
        localValidationError = nil
        state.authError = nil

        switch result {
        case let .success(authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let tokenString = String(data: tokenData, encoding: .utf8) else {
                localValidationError = "未能获取 Apple 登录凭证，请重试。"
                return
            }

            let formatter = PersonNameComponentsFormatter()
            let fullName = credential.fullName.map { formatter.string(from: $0) } ?? ""
            let emailValue = credential.email

            Task {
                await state.loginWithApple(
                    identityToken: tokenString,
                    fullName: fullName,
                    email: emailValue
                )
            }
        case let .failure(error):
            let nsErr = error as NSError
            if nsErr.domain == ASAuthorizationError.errorDomain,
               nsErr.code == ASAuthorizationError.canceled.rawValue {
                return
            }
            localValidationError = "Apple 登录失败：\(error.localizedDescription)"
        }
    }
}
