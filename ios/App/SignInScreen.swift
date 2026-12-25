import AuthenticationServices
import CryptoKit
import RunLeoCore
import SwiftUI

struct SignInScreen: View {
    /// Address of the public service, set when the app is built. Empty in builds for self-hosting.
    private static let publicServer = (Bundle.main.object(forInfoDictionaryKey: "RunLeoServer") as? String) ?? ""

    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.colorScheme) private var scheme
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var options: AuthOptions?
    @State private var ownServer = false
    @State private var withPassword = false
    @State private var busy = false
    @State private var error: String?
    @State private var nonce = ""

    var body: some View {
        ZStack(alignment: .bottom) {
            Backdrop(theme: ListTheme.byID["philippines"]!)
            VStack(spacing: 8) {
                Text("RunLeo").font(.system(size: 40, weight: .bold))
                Text(tr("Tasks, lists and reminders on your phone and computer")).font(.title3.weight(.medium)).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .padding(.top, 90)
            .frame(maxHeight: .infinity, alignment: .top)
            panel
        }
        .task {
            guard server.isEmpty else { return }
            server = model.db.server.isEmpty ? Self.publicServer : model.db.server
            username = model.db.username
            ownServer = Self.publicServer.isEmpty || server != Self.publicServer
            if !server.isEmpty { await connect() }
        }
    }

    private var panel: some View {
        VStack(spacing: 10) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            }
            if let options { methods(options) } else if ownServer { address } else {
                ProgressView().frame(height: 54).opacity(busy ? 1 : 0)
                if !busy { button(tr("Try again"), prominent: true) { await connect() } }
            }
            footer
        }
        .padding(16)
        .glassEffect(.regular.tint(Color(.systemBackground).opacity(0.75)), in: .rect(cornerRadius: 40))
        .padding(8)
        .disabled(busy)
        .animation(.default, value: withPassword)
        .animation(.default, value: options)
    }

    @ViewBuilder private var address: some View {
        field(TextField(tr("Server address"), text: $server).textContentType(.URL).keyboardType(.URL).accessibilityIdentifier("server"))
            .onSubmit { Task { await connect() } }
        button(busy ? tr("Connecting…") : tr("Continue"), prominent: true) { await connect() }
    }

    @ViewBuilder private func methods(_ o: AuthOptions) -> some View {
        if withPassword {
            field(TextField(tr("Username"), text: $username).textContentType(.username).accessibilityIdentifier("username"))
            // TEMPORARY: find out why typed letters get lost
            let variant = ProcessInfo.processInfo.environment["RUNLEO_VARIANT"] ?? "0"
            Group {
                switch variant {
                case "1": field(SecureField(tr("Password"), text: $password).accessibilityIdentifier("password"))
                case "2": SecureField(tr("Password"), text: $password).accessibilityIdentifier("password")
                case "3": field(SecureField(tr("Password"), text: $password).textContentType(.password).keyboardType(.asciiCapable).accessibilityIdentifier("password"))
                default: field(SecureField(tr("Password"), text: $password).textContentType(.password).accessibilityIdentifier("password")).onSubmit { Task { await signIn() } }
                }
            }
            .onChange(of: password) {
                let f = "/tmp/ios-shots/letters-\(variant).txt"
                try? (((try? String(contentsOfFile: f, encoding: .utf8)) ?? "") + "\(Date().timeIntervalSince1970) \(password)\n").write(toFile: f, atomically: true, encoding: .utf8)
            }
            button(busy ? tr("Connecting…") : tr("Sign in"), prominent: true) { await signIn() }
        } else {
            if o.apple {
                SignInWithAppleButton(.continue) { request in
                    nonce = Self.secret()
                    request.requestedScopes = [.email]
                    request.nonce = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
                } onCompletion: { result in Task { await finishApple(result) } }
                .signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
                .frame(height: 54)
                .clipShape(.capsule)
            }
            if o.providers.contains("google") { button(tr("Continue with Google")) { await open("google") } }
            if o.providers.contains("microsoft") { button(tr("Continue with Microsoft")) { await open("microsoft") } }
        }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 24) {
            if let options, !options.providers.isEmpty || options.apple {
                link(withPassword ? tr("Back") : tr("Sign in with a password")) { withPassword.toggle() }
            }
            if options != nil || !ownServer {
                link(Self.publicServer.isEmpty || ownServer ? tr("Another server") : tr("I have my own server")) {
                    options = nil
                    error = nil
                    ownServer = true
                    if server == Self.publicServer { server = "" }
                }
            } else if !Self.publicServer.isEmpty {
                link(tr("Back")) {
                    server = Self.publicServer
                    ownServer = false
                    Task { await connect() }
                }
            }
        }
        if options?.terms == true {
            let page = API.normalize(server)
            Text(.init(tr("By signing in, you accept the [terms of service]({0}/terms) and the [privacy policy]({0}/privacy).", page)))
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    private func field(_ content: some View) -> some View {
        content
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 20)
            .frame(height: 54)
            .background(Color(.systemBackground), in: .capsule)
            .overlay { Capsule().strokeBorder(Color(.separator), lineWidth: 1) }
    }

    private func button(_ title: String, prominent: Bool = false, action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Text(title).fontWeight(.semibold).frame(maxWidth: .infinity).frame(height: 54)
                .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(Color.primary))
                .background(prominent ? AnyShapeStyle(Color(hex: 0x0F766E)) : AnyShapeStyle(Color(.systemBackground)), in: .capsule)
                .overlay { if !prominent { Capsule().strokeBorder(Color(.separator), lineWidth: 1) } }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.subheadline.weight(.medium)).frame(minHeight: 44)
    }

    // MARK: Actions

    private func run(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = nil
        do { try await action() } catch let e as APIError { error = e.text } catch { self.error = tr("Sign-in failed. Please try again.") }
        busy = false
    }

    private func connect() async {
        guard !server.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        await run {
            let o = try await API(server: server).authOptions()
            model.edit { $0.set("terms", .bool(o.terms)) }
            withPassword = o.providers.isEmpty && !o.apple
            options = o
        }
    }

    private var device: String { UIDevice.current.name }

    private func signIn() async {
        await run {
            let s = try await API(server: server).login(username: username.trimmingCharacters(in: .whitespaces), password: password, device: device)
            await model.signIn(s)
        }
    }

    private static func secret() -> String { Data((0..<32).map { _ in UInt8.random(in: 0...255) }).urlSafe }

    /// Google and Microsoft open in the system browser, so the app never sees their passwords.
    private func open(_ provider: String) async {
        await run {
            let api = API(server: server), state = Self.secret(), verifier = Self.secret()
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).urlSafe
            guard let start = api.startURL(provider: provider, state: state, challenge: challenge, language: appLanguage) else { throw APIError.notRunLeo }
            let result: URL
            do {
                result = try await browser.authenticate(using: start, callback: .customScheme("runleo"), additionalHeaderFields: [:])
            } catch ASWebAuthenticationSessionError.canceledLogin { return }
            let items = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard value("state") == state else { throw APIError.signInFailed }
            guard let code = value("code") else { throw APIError.refused(value("error") ?? "failed") }
            await model.signIn(try await api.exchange(code: code, verifier: verifier, device: device))
        }
    }

    private func finishApple(_ result: Result<ASAuthorization, Error>) async {
        await run {
            let credential: ASAuthorizationCredential
            do { credential = try result.get().credential } catch ASAuthorizationError.canceled { return }
            guard let apple = credential as? ASAuthorizationAppleIDCredential,
                  let code = apple.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) else { throw APIError.signInFailed }
            await model.signIn(try await API(server: server).apple(code: code, nonce: nonce, device: device))
        }
    }
}

extension Data {
    var urlSafe: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
