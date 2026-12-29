// Connections & Integrations: Local-First (EventKit, Keychain Trello, Bookmarked Vault, BYOK AI)
// and optional Self-Hosted Server mode. Shared with the iOS app.
import AuthenticationServices
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class GoogleWebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleWebAuthPresenter()

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(macOS)
        return NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
        #else
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let scene else {
            preconditionFailure("No active UIWindowScene available for authentication.")
        }
        return scene.windows.first { $0.isKeyWindow } ?? scene.windows.first ?? UIWindow(windowScene: scene)
        #endif
    }
}

struct Connections: Decodable {
    struct Account: Decodable {
        var label: String?
        var email: String?
        var connected: Bool?
    }
    struct Google: Decodable {
        var oauthConfigured: Bool?
        var clientIdPreview: String?
        var hasClientSecret: Bool?
        var redirectUri: String?
        var customRedirectUri: String?
        var accounts: [String: Account]?
    }
    struct Trello: Decodable {
        var configured: Bool?
        var keyPreview: String?
        var hasToken: Bool?
    }
    struct AI: Decodable {
        var configured: Bool?
        var keyPreview: String?
        var proxyUrl: String?
        var defaultModel: String?
    }
    var google: Google?
    var trello: Trello?
    var ai: AI?
}

struct APIToken: Decodable, Identifiable {
    var id: String
    var name: String
    var prefix: String?
    var createdAt: String?
    var lastUsedAt: String?
    var token: String?
}

@MainActor
final class ConnectionsModel: ObservableObject {
    @Published var status: Connections?
    @Published var tokens: [APIToken]?
    @Published var created: APIToken?
    @Published var problem: String?
    @Published var saved: String?
    @Published var busy = false
    @Published var signedOut = false
    @Published var ask: Question?

    // Local-First Keychain & Vault & BYOK AI & Direct Google fields
    @Published var localGoogleClientID = ""
    @Published var localGoogleClientSecret = ""
    @Published var localGoogleAccounts: [DirectGoogleAccount] = []
    private var googleAuthSession: ASWebAuthenticationSession?
    @Published var localTrelloKey = ""
    @Published var localTrelloToken = ""
    @Published var aiConfig = BYOKAIConfig.load()
    @Published var localAIKey = ""
    @Published var vaultSettings = LocalVaultSettings.load()
    @Published var vaultExcludedCSV = LocalVaultSettings.load().excludedFolders.joined(separator: ", ")
    @Published var vaultName = LocalVaultEngine.shared.vaultDisplayName
    @Published var showingVaultImporter = false

    // Self-Hosted Server fields
    @Published var clientID = ""
    @Published var clientSecret = ""
    @Published var redirectURI = ""
    @Published var trelloKey = ""
    @Published var trelloToken = ""
    @Published var tokenName = ""
    @Published var aiKey = ""
    @Published var aiURL = ""
    @Published var aiModel = ""

    struct Question {
        var title: String
        var message: String
        var button: String
        var action: () async -> Void
    }

    private var savedRedirect: String { status?.google?.customRedirectUri ?? "" }
    var googleEdited: Bool { !trimmed(clientID).isEmpty || !trimmed(clientSecret).isEmpty || trimmed(redirectURI) != savedRedirect }
    var trelloEdited: Bool { !trimmed(trelloKey).isEmpty || !trimmed(trelloToken).isEmpty }

    private var savedAI: [String] {
        [status?.ai?.proxyUrl ?? "", status?.ai?.defaultModel ?? ""]
    }
    private var typedAI: [String] { [aiURL, aiModel].map(trimmed) }
    var aiEdited: Bool { !trimmed(aiKey).isEmpty || typedAI != savedAI }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    func refreshLocalState() {
        localGoogleAccounts = DirectGoogleCalendarClient.shared.accounts()
        aiConfig = BYOKAIConfig.load()
        vaultSettings = LocalVaultSettings.load()
        vaultExcludedCSV = vaultSettings.excludedFolders.joined(separator: ", ")
        vaultName = LocalVaultEngine.shared.vaultDisplayName
    }

    func saveLocalGoogleClient() {
        let cid = trimmed(localGoogleClientID)
        let secret = trimmed(localGoogleClientSecret)
        if !cid.isEmpty { KeychainSecrets.writeString(cid, for: .googleOAuthClientID) }
        if !secret.isEmpty { KeychainSecrets.writeString(secret, for: .googleOAuthClientSecret) }
        localGoogleClientID = ""
        localGoogleClientSecret = ""
        problem = nil
        saved = "Google OAuth client saved to Keychain."
    }

    func signInDirectGoogle(_ store: Store) {
        let typedID = trimmed(localGoogleClientID)
        let clientID = typedID.isEmpty ? (KeychainSecrets.readString(.googleOAuthClientID) ?? "") : typedID
        let typedSecret = trimmed(localGoogleClientSecret)
        let clientSecret = typedSecret.isEmpty ? KeychainSecrets.readString(.googleOAuthClientSecret) : typedSecret
        if !typedID.isEmpty { KeychainSecrets.writeString(typedID, for: .googleOAuthClientID) }
        if !typedSecret.isEmpty { KeychainSecrets.writeString(typedSecret, for: .googleOAuthClientSecret) }

        let session: GooglePKCESession
        do {
            session = try DirectGoogleCalendarClient.makePKCESession(clientId: clientID, clientSecret: clientSecret)
        } catch {
            problem = error.localizedDescription
            return
        }

        busy = true
        problem = nil
        saved = nil
        let auth = ASWebAuthenticationSession(
            url: session.authURL,
            callbackURLScheme: session.callbackScheme
        ) { [weak self, weak store] callbackURL, error in
            Task { @MainActor in
                guard let self else { return }
                self.googleAuthSession = nil
                if let error {
                    let ns = error as NSError
                    if !(ns.domain == ASWebAuthenticationSessionErrorDomain && ns.code == ASWebAuthenticationSessionError.canceledLogin.rawValue) {
                        self.problem = error.localizedDescription
                    }
                    self.busy = false
                    return
                }
                guard let callbackURL, let store else {
                    self.busy = false
                    return
                }
                do {
                    let acct = try await store.localDataSource.google.completeSignIn(callbackURL: callbackURL, session: session)
                    self.localGoogleAccounts = store.localDataSource.google.accounts()
                    self.localGoogleClientID = ""
                    self.localGoogleClientSecret = ""
                    self.saved = "Connected Google account \(acct.email)."
                    await store.loadCalendars()
                    await store.refresh(force: true)
                } catch {
                    self.problem = error.localizedDescription
                }
                self.busy = false
            }
        }
        auth.presentationContextProvider = GoogleWebAuthPresenter.shared
        auth.prefersEphemeralWebBrowserSession = false
        googleAuthSession = auth
        if !auth.start() {
            googleAuthSession = nil
            busy = false
            problem = "Could not open Google sign-in."
        }
    }

    func disconnectDirectGoogle(_ account: DirectGoogleAccount, _ store: Store) {
        ask = Question(
            title: "Disconnect \(account.email)?",
            message: "Lumetto will remove this Google account's tokens from Keychain on this device.",
            button: "Disconnect"
        ) { [weak self] in
            store.localDataSource.google.disconnect(accountSlug: account.accountSlug)
            self?.localGoogleAccounts = store.localDataSource.google.accounts()
            self?.saved = "Disconnected \(account.email)."
            await store.loadCalendars()
            await store.refresh(force: true)
        }
    }

    func saveLocalTrello(_ store: Store) {
        let key = trimmed(localTrelloKey)
        let tok = trimmed(localTrelloToken)
        if !key.isEmpty { KeychainSecrets.writeString(key, for: .trelloAPIKey) }
        if !tok.isEmpty { KeychainSecrets.writeString(tok, for: .trelloToken) }
        localTrelloKey = ""
        localTrelloToken = ""
        saved = "Trello credentials saved to Keychain."
        Task { await store.refresh(force: true) }
    }

    func clearLocalTrello(_ store: Store) {
        KeychainSecrets.delete(.trelloAPIKey)
        KeychainSecrets.delete(.trelloToken)
        saved = "Trello disconnected."
        Task { await store.refresh(force: true) }
    }

    func saveLocalAI(_ store: Store) {
        aiConfig.save()
        let key = trimmed(localAIKey)
        if !key.isEmpty {
            KeychainSecrets.writeString(key, for: .aiAPIKey)
            localAIKey = ""
        }
        saved = "AI provider settings saved."
        Task { await AgentModel.shared.load(store, refresh: true) }
    }

    func clearLocalAIKey(_ store: Store) {
        KeychainSecrets.delete(.aiAPIKey)
        saved = "AI API key removed from Keychain."
        Task { await AgentModel.shared.load(store, refresh: true) }
    }

    func saveLocalVaultSettings() {
        var next = vaultSettings
        next.excludedFolders = vaultExcludedCSV
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if next.prepNotesSubfolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            next.prepNotesSubfolder = "Meeting Notes"
        }
        next.save()
        vaultSettings = next
        saved = "Vault settings saved."
    }

    func load(_ store: Store) async {
        refreshLocalState()
        guard store.dataMode == .selfHosted else {
            problem = nil
            return
        }
        struct Tokens: Decodable { var tokens: [APIToken] }
        do {
            let new = try JSONDecoder().decode(Connections.self, from: await API.send("GET", "/settings/connections"))
            if status == nil || trimmed(redirectURI) == savedRedirect { redirectURI = new.google?.customRedirectUri ?? "" }
            if status == nil || typedAI == savedAI {
                aiURL = new.ai?.proxyUrl ?? ""
                aiModel = new.ai?.defaultModel ?? ""
            }
            status = new
            tokens = try JSONDecoder().decode(Tokens.self, from: await API.send("GET", "/settings/tokens")).tokens
            problem = nil
            signedOut = false
        } catch is NeedsSignIn {
            signedOut = true
            problem = NeedsSignIn().localizedDescription
        } catch {
            problem = error.localizedDescription
        }
    }

    private func run(_ done: String?, _ store: Store, _ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        saved = nil
        do {
            try await work()
            await load(store)
            saved = done
        } catch {
            problem = error.localizedDescription
        }
    }

    func saveGoogle(_ store: Store) {
        var body: [String: Any] = [:]
        if !trimmed(clientID).isEmpty { body["google_client_id"] = trimmed(clientID) }
        if !trimmed(clientSecret).isEmpty { body["google_client_secret"] = trimmed(clientSecret) }
        if trimmed(redirectURI) != savedRedirect {
            if trimmed(redirectURI).isEmpty { body["clear"] = ["google_redirect_uri"] }
            else { body["google_redirect_uri"] = trimmed(redirectURI) }
        }
        let replacing = status?.google?.oauthConfigured == true
        save(body, replacing: replacing, what: "Google OAuth settings", store) { [weak self] in
            self?.clientID = ""
            self?.clientSecret = ""
        }
    }

    func saveTrello(_ store: Store) {
        var body: [String: Any] = [:]
        if !trimmed(trelloKey).isEmpty { body["trello_api_key"] = trimmed(trelloKey) }
        if !trimmed(trelloToken).isEmpty { body["trello_token"] = trimmed(trelloToken) }
        save(body, replacing: status?.trello?.hasToken == true, what: "Trello keys", store) { [weak self] in
            self?.trelloKey = ""
            self?.trelloToken = ""
        }
    }

    func saveAI(_ store: Store) {
        var body: [String: Any] = [:]
        var clear: [String] = []
        if !trimmed(aiKey).isEmpty { body["ai_proxy_api_key"] = trimmed(aiKey) }
        for (field, (typed, saved)) in zip(["ai_proxy_url", "ai_default_model"],
                                           zip(typedAI, savedAI)) where typed != saved {
            if typed.isEmpty { clear.append(field) } else { body[field] = typed }
        }
        if !clear.isEmpty { body["clear"] = clear }
        save(body, replacing: !trimmed(aiKey).isEmpty && status?.ai?.configured == true, what: "AI API key", store) {
            [weak self] in
            self?.aiKey = ""
            Task { await AgentModel.shared.load(store, refresh: true) }
        }
    }

    private func save(_ body: [String: Any], replacing: Bool, what: String, _ store: Store,
                      then: @escaping () -> Void) {
        let send: () async -> Void = { [weak self] in
            await self?.run("Saved.", store) {
                _ = try await API.send("POST", "/settings/connections", body: body)
                then()
                Self.reload(store)
            }
        }
        if replacing {
            ask = Question(title: "Replace the saved \(what)?",
                           message: "The server can't show the old ones again, and every device uses the new ones.",
                           button: "Replace", action: send)
        } else {
            Task { await send() }
        }
    }

    func disconnect(_ account: String, name: String, _ store: Store) {
        ask = Question(title: "Disconnect \(name) from Google Calendar?",
                       message: "Every device loses editing for this account until you sign in again.",
                       button: "Disconnect") { [weak self] in
            await self?.run("\(name) disconnected.", store) {
                _ = try await API.send("POST", "/auth/google/disconnect", query: ["account": account])
                Self.reload(store)
            }
        }
    }

    func create(_ store: Store) {
        let name = String(trimmed(tokenName).prefix(80))
        guard !name.isEmpty else { return }
        Task {
            await run(nil, store) {
                created = try JSONDecoder().decode(APIToken.self, from: await API.send("POST", "/settings/tokens", body: ["name": name]))
                tokenName = ""
            }
        }
    }

    func revoke(_ token: APIToken, _ store: Store) {
        ask = Question(title: "Revoke “\(token.name)”?",
                       message: "Anything still using this token stops working. This can't be undone.",
                       button: "Revoke") { [weak self] in
            await self?.run("Token revoked.", store) {
                _ = try await API.send("DELETE", "/settings/tokens/\(API.escape(token.id))")
                if self?.created?.id == token.id { self?.created = nil }
            }
        }
    }

    private static func reload(_ store: Store) {
        Task {
            await store.refresh(force: true)
            await store.loadCalendars()
        }
    }
}

struct ConnectionsForm: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var entitlements = EntitlementStore.shared
    @Environment(\.openURL) private var openURL
    @StateObject private var model = ConnectionsModel()
    @ObservedObject private var agentModel = AgentModel.shared

    #if os(macOS)
    private let returned = NSApplication.didBecomeActiveNotification
    private let device = "this Mac"
    #else
    private let returned = UIApplication.didBecomeActiveNotification
    private let device = "this device"
    #endif

    var body: some View {
        Form {
            proSection
            modeSection
            if let saved = model.saved {
                Section { Label(saved, systemImage: "checkmark.circle").foregroundStyle(Color.personal) }
            }
            if store.isLocalMode {
                localGoogleSection
                localTrelloSection
                localVaultSection
                localAISection
            } else {
                #if os(macOS)
                ServerSettings {
                    store.overviewETag = nil
                    Task { await store.refresh(); await model.load(store) }
                }
                #endif
                if let problem = model.problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color.brass)
                        Button("Try again") { Task { await model.load(store) } }
                    }
                }
                if let status = model.status {
                    accounts(status.google)
                    googleKeys(status.google)
                    trello(status.trello)
                    if let ai = status.ai { agent(ai) }
                    tokens
                } else if model.problem == nil {
                    ProgressView()
                }
            }
        }
        .disabled(model.busy)
        .task(id: store.dataMode) { await model.load(store) }
        .onChange(of: model.signedOut) { _, out in if out && !store.isLocalMode { store.needsSignIn = true } }
        .task { await agentModel.load(store) }
        .onReceive(NotificationCenter.default.publisher(for: returned)) { _ in Task { await model.load(store) } }
        .onDisappear { model.created = nil }
        .fileImporter(isPresented: $model.showingVaultImporter, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                do {
                    try LocalVaultEngine.shared.saveFolderBookmark(url)
                    model.vaultName = LocalVaultEngine.shared.vaultDisplayName
                    model.saved = "Vault folder connected."
                } catch {
                    model.problem = error.localizedDescription
                }
            }
        }
        .confirmationDialog(model.ask?.title ?? "", isPresented: Binding(
            get: { model.ask != nil }, set: { if !$0 { model.ask = nil } }
        ), titleVisibility: .visible, presenting: model.ask) { question in
            Button(question.button, role: .destructive) { Task { await question.action() } }
        } message: { Text($0.message) }
    }

    // MARK: - Lumetto Pro & Mode Sections

    private var proSection: some View {
        Section("Lumetto Pro") {
            LabeledContent("Plan", value: entitlements.activePlanSummary)
            HStack {
                if !entitlements.isPro {
                    Button("Upgrade to Lumetto Pro…") { entitlements.paywallFeature = .smartScheduling }
                        .buttonStyle(.borderedProminent).tint(Color.brass)
                }
                if entitlements.isStoreKitPro {
                    Button("Manage Subscription") { openURL(EntitlementStore.manageSubscriptionsURL) }
                        .buttonStyle(.bordered)
                }
                Button("Restore Purchases") { Task { await entitlements.restorePurchases() } }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var modeSection: some View {
        Section {
            Picker("Engine", selection: $store.dataMode) {
                ForEach(LumettoMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Data Mode")
        } footer: {
            Text(store.isLocalMode
                 ? "Runs 100% on-device using Apple EventKit calendars & reminders, Keychain Trello, bookmarked Markdown folders, and private iCloud sync. No server required."
                 : "Advanced mode: connects to your own self-hosted Lumetto server.")
        }
    }

    // MARK: - Local-First Direct Integrations

    private var localGoogleSection: some View {
        let hasClientID = KeychainSecrets.readString(.googleOAuthClientID) != nil
        let hasSecret = KeychainSecrets.readString(.googleOAuthClientSecret) != nil
        return Section {
            ForEach(model.localGoogleAccounts) { acct in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(acct.email)
                        if let name = acct.name, !name.isEmpty {
                            Text(name).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Disconnect", role: .destructive) {
                        model.disconnectDirectGoogle(acct, store)
                    }
                    .buttonStyle(.borderless)
                }
            }
            field("OAuth Client ID", $model.localGoogleClientID, saved: hasClientID ? "Saved in Keychain" : "…apps.googleusercontent.com")
            field("Client secret (optional)", $model.localGoogleClientSecret, saved: hasSecret ? "Saved in Keychain" : "Optional", secret: true)
            HStack {
                Button("Save Client ID") { model.saveLocalGoogleClient() }
                    .disabled(model.localGoogleClientID.trimmingCharacters(in: .whitespaces).isEmpty
                              && model.localGoogleClientSecret.trimmingCharacters(in: .whitespaces).isEmpty)
                Button(model.localGoogleAccounts.isEmpty ? "Sign in with Google" : "Add Another Account") {
                    model.signInDirectGoogle(store)
                }
                .disabled(!hasClientID && model.localGoogleClientID.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Link("Create an OAuth Client ID in Google Cloud", destination: URL(string: "https://console.cloud.google.com/apis/credentials")!)
        } header: {
            Text("Google Calendar (Direct)")
        } footer: {
            Text("Connect Google directly (PKCE, stored in Apple Keychain) to create, subscribe to, rename, recolor, and delete Google Calendars without a server. Use an iOS OAuth Client ID from Google Cloud Console.")
        }
    }

    private var localTrelloSection: some View {
        let connected = store.localDataSource.trello.isConfigured
        return Section {
            field("API key", $model.localTrelloKey, saved: KeychainSecrets.readString(.trelloAPIKey) != nil ? "Saved in Keychain" : nil)
            field("Token", $model.localTrelloToken, saved: KeychainSecrets.readString(.trelloToken) != nil ? "Saved in Keychain" : nil, secret: true)
            HStack {
                Button("Save Trello Keys") { model.saveLocalTrello(store) }
                    .disabled(model.localTrelloKey.trimmingCharacters(in: .whitespaces).isEmpty && model.localTrelloToken.trimmingCharacters(in: .whitespaces).isEmpty)
                if connected {
                    Button("Disconnect", role: .destructive) { model.clearLocalTrello(store) }
                }
            }
            Link("Get a Trello API key & token", destination: URL(string: "https://trello.com/power-ups/admin")!)
        } header: {
            Text("Trello (Direct)")
        } footer: {
            Text(connected ? "Connected directly to api.trello.com using your Apple Keychain." : "Optional. Connect Trello directly without running a server.")
        }
    }

    private var localVaultSection: some View {
        Section {
            LabeledContent("Vault folder", value: model.vaultName ?? "Not selected")
            HStack {
                Button(model.vaultName == nil ? "Choose Vault Folder…" : "Change Folder…") {
                    #if os(macOS)
                    if pickLocalVaultFolder() {
                        model.vaultName = LocalVaultEngine.shared.vaultDisplayName
                        model.saved = "Vault folder connected."
                    }
                    #else
                    model.showingVaultImporter = true
                    #endif
                }
                if model.vaultName != nil {
                    Button("Disconnect", role: .destructive) {
                        LocalVaultEngine.shared.clearBookmark()
                        model.vaultName = nil
                        model.saved = "Vault disconnected."
                    }
                }
            }
            field("Prep notes subfolder", $model.vaultSettings.prepNotesSubfolder, saved: "Meeting Notes")
            field("Excluded folders", $model.vaultExcludedCSV, saved: "node_modules, templates, private, backups")
            field("People folder (optional)", $model.vaultSettings.peopleSubfolder, saved: "e.g. People")
            field("Templates folder (optional)", $model.vaultSettings.templatesSubfolder, saved: "e.g. Templates")
            Button("Save Vault Settings") { model.saveLocalVaultSettings() }
        } header: {
            HStack(spacing: 6) {
                Text("Markdown / Obsidian Vault")
                ProBadge(feature: .vaultIntegration)
            }
        } footer: {
            Text("Accessed via Apple Security-Scoped Bookmarks. Hidden dot-folders and symlink escapes are always excluded, and prep notes never overwrite existing files.")
        }
    }

    private var localAISection: some View {
        let hasKey = KeychainSecrets.readString(.aiAPIKey) != nil
        return Section {
            Picker("Provider", selection: $model.aiConfig.provider) {
                ForEach(AIProviderKind.allCases) { Text($0.title).tag($0) }
            }
            if model.aiConfig.provider != .appleOnDevice {
                field("Base URL", $model.aiConfig.baseURL, saved: model.aiConfig.provider.defaultBaseURL)
                field("Model", $model.aiConfig.model, saved: model.aiConfig.provider.defaultModel)
                if model.aiConfig.provider.requiresAPIKey {
                    field("API key", $model.localAIKey, saved: hasKey ? "Saved in Keychain" : nil, secret: true)
                }
            }
            HStack {
                Button("Save AI Settings") { model.saveLocalAI(store) }
                if hasKey {
                    Button("Remove API Key", role: .destructive) { model.clearLocalAIKey(store) }
                }
            }
        } header: {
            HStack(spacing: 6) {
                Text("AI Assistant (BYOK)")
                ProBadge(feature: .aiAssistant)
            }
        } footer: {
            Text(model.aiConfig.provider == .appleOnDevice
                 ? (BYOKAIClient.isOnDeviceAvailable
                    ? "Apple Intelligence is available on this device with zero API keys."
                    : "Apple Intelligence is not enabled on this device. Choose OpenAI, Anthropic, Ollama, or a custom endpoint.")
                 : "Bring your own API key (stored in Apple Keychain) or connect a local Ollama instance.")
        }
    }

    // MARK: - Self-Hosted Server Sections

    private func accounts(_ google: Connections.Google?) -> some View {
        Section {
            ForEach(["work", "personal"], id: \.self) { id in
                let account = google?.accounts?[id]
                let name = account?.label ?? (id == "work" ? "Work" : "Personal")
                let connected = account?.connected == true
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading) {
                        Text(name)
                        Text([account?.email, connected ? "Connected" : "Read-only calendar feed"]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(connected ? "Sign in again" : "Sign in with Google") { signIn(id) }
                            .disabled(google?.oauthConfigured != true)
                        if connected {
                            Button("Disconnect", role: .destructive) { model.disconnect(id, name: name, store) }
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        } header: {
            Text("Google Calendar (Self-Hosted)")
        } footer: {
            Text(google?.oauthConfigured == true
                 ? "Signing in opens your browser. Come back here when it's done."
                 : "Save the OAuth client ID and secret below first.")
        }
    }

    private func signIn(_ account: String) {
        var parts = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)!
        parts.path = "/api/v1/auth/google/start"
        parts.queryItems = [URLQueryItem(name: "account", value: account)]
        openURL(parts.url!)
    }

    private func googleKeys(_ google: Connections.Google?) -> some View {
        Section {
            field("Client ID", $model.clientID, saved: google?.clientIdPreview)
            field("Client secret", $model.clientSecret, saved: google?.hasClientSecret == true ? "Saved" : nil, secret: true)
            field("Redirect URI override", $model.redirectURI, saved: "Optional")
            if let uri = google?.redirectUri, !uri.isEmpty {
                LabeledContent("Redirect URI in use") { Text(uri).textSelection(.enabled) }
                Button("Copy redirect URI") { copy(uri) }
            }
            Button("Save Google keys") { model.saveGoogle(store) }.disabled(!model.googleEdited)
        } header: {
            Text("Google OAuth client")
        }
    }

    private func trello(_ trello: Connections.Trello?) -> some View {
        Section {
            field("API key", $model.trelloKey, saved: trello?.keyPreview)
            field("Token", $model.trelloToken, saved: trello?.hasToken == true ? "Saved" : nil, secret: true)
            Button("Save Trello keys") { model.saveTrello(store) }.disabled(!model.trelloEdited)
            Link("Get a key and token", destination: URL(string: "https://trello.com/power-ups/admin")!)
        } header: {
            Text("Trello (Server)")
        } footer: {
            Text(trello?.configured == true ? "Connected. Leave a field empty to keep what's saved." : "Not set up.")
        }
    }

    private func agent(_ ai: Connections.AI) -> some View {
        Section {
            field("Endpoint URL", $model.aiURL, saved: "https://api.openai.com/v1")
            field("API key", $model.aiKey, saved: ai.keyPreview, secret: true)
            modelChoice("Default model", $model.aiModel, none: "Automatic")
            Button("Save AI settings") { model.saveAI(store) }.disabled(!model.aiEdited)
        } header: {
            Text("AI Assistant (Server BYOK)")
        } footer: {
            Text(ai.configured == true ? "Connected. Leave the key empty to keep what's saved." : "Not set up. Add an OpenAI, Anthropic, or Ollama endpoint on your server.")
        }
    }

    private var tokens: some View {
        Section {
            if let created = model.created, let secret = created.token {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Copy “\(created.name)” now. It won't be shown again.").font(.callout.weight(.semibold))
                    Text(secret).font(.callout.monospaced()).textSelection(.enabled)
                    Button("Copy token") { copy(secret) }.buttonStyle(.bordered)
                }
            }
            ForEach(model.tokens ?? []) { token in
                HStack {
                    VStack(alignment: .leading) {
                        Text(token.name)
                        Text("\(token.prefix ?? "")… · \(token.lastUsedAt.map { "Used \($0.prefix(10))" } ?? "Never used")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Revoke", role: .destructive) { model.revoke(token, store) }.buttonStyle(.borderless)
                }
            }
            if model.tokens?.isEmpty == true { Text("No API tokens yet.").foregroundStyle(.secondary) }
            field("New token", $model.tokenName, saved: "Name, e.g. Shortcuts")
            Button("Create token") { model.create(store) }
                .disabled(model.tokenName.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: {
            Text("API tokens")
        } footer: {
            Text("For Shortcuts and other tools on \(device).")
        }
    }

    @ViewBuilder private func modelChoice(_ label: String, _ choice: Binding<String>, none: String) -> some View {
        let ids = (agentModel.status?.models ?? []).map(\.id)
        if ids.isEmpty {
            field(label, choice, saved: none)
        } else {
            Picker(label, selection: choice) {
                Text(none).tag("")
                if !choice.wrappedValue.isEmpty && !ids.contains(choice.wrappedValue) {
                    Text(choice.wrappedValue).tag(choice.wrappedValue)
                }
                ForEach(ids, id: \.self) { Text($0).tag($0) }
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>, saved: String?, secret: Bool = false) -> some View {
        let prompt = saved.map { Text($0) }
        #if os(macOS)
        return Group {
            if secret {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(label).fixedSize().accessibilityHidden(true)
                    SecureField(label, text: text, prompt: prompt).labelsHidden().multilineTextAlignment(.leading)
                }
            } else {
                SheetField(label: label, text: text, prompt: prompt)
            }
        }
        .autocorrectionDisabled()
        #else
        return VStack(alignment: .leading) {
            Text(label).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            if secret {
                SecureField(label, text: text, prompt: prompt)
            } else {
                TextField(label, text: text, prompt: prompt)
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        #endif
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
