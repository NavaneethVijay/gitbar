import SwiftUI

/// System Settings-style sidebar + detail: General, then one row per
/// `ProviderKind` — available ones expand to their accounts and "Add
/// Account", the rest show "Soon". A new provider module appears automatically.
struct SettingsView: View {
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var favoriteStore: FavoriteRepoStore
    let updater: AppUpdater
    let notificationStore: NotificationStore
    @ObservedObject var navigator: SettingsNavigator

    enum Selection: Hashable {
        case general
        case notifications
        case account(UUID)
        case addAccount(ProviderKind)
        case comingSoon(ProviderKind)
    }

    @State private var selection: Selection?
    @State private var expandedProviders = Set(ProviderKind.allCases)

    var body: some View {
        NavigationSplitView {
            sidebar
                // Like System Settings: a fixed sidebar, no collapse toggle.
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            detail
        }
        .onAppear {
            if selection == nil { selection = defaultSelection }
        }
        // Another window asked for a page ("Account Settings…").
        .onReceive(navigator.$request.compactMap { $0 }) { request in
            selection = request
            if case .addAccount(let provider) = request { expandedProviders.insert(provider) }
            navigator.request = nil
        }
        .onChange(of: accountStore.accounts.map(\.id)) { _, ids in
            // The selected account was just disconnected.
            if case .account(let id) = selection, !ids.contains(id) {
                selection = defaultSelection
            }
        }
    }

    private var defaultSelection: Selection {
        if let account = accountStore.accounts.first { return .account(account.id) }
        return .addAccount(ProviderKind.allCases.first(where: \.isAvailable) ?? .github)
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Label("General", systemImage: "gearshape")
                .tag(Selection.general)
            Label("Notifications", systemImage: "bell.badge")
                .tag(Selection.notifications)
            // Providers as full rows with accounts nested beneath (Internet Accounts style).
            Section("Accounts") {
                ForEach(ProviderKind.allCases) { provider in
                    if provider.isAvailable {
                        DisclosureGroup(isExpanded: expandedBinding(provider)) {
                            ForEach(accountStore.accounts(for: provider)) { account in
                                AccountRow(account: account, tint: accountStore.color(for: account.id).color).tag(Selection.account(account.id))
                            }
                            Label("Add Account", systemImage: "plus.circle")
                                .tag(Selection.addAccount(provider))
                        } label: {
                            ProviderRow(provider: provider)
                        }
                    } else {
                        ProviderRow(provider: provider, isComingSoon: true)
                            .tag(Selection.comingSoon(provider))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func expandedBinding(_ provider: ProviderKind) -> Binding<Bool> {
        Binding(
            get: { expandedProviders.contains(provider) },
            set: { isExpanded in
                if isExpanded { expandedProviders.insert(provider) } else { expandedProviders.remove(provider) }
            }
        )
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .general:
            GeneralSettingsView(updater: updater)
        case .notifications:
            NotificationsSettingsView(accountStore: accountStore, notificationStore: notificationStore)
        case .account(let id):
            if let account = accountStore.accounts.first(where: { $0.id == id }) {
                AccountDetailView(account: account, accountStore: accountStore, favoriteStore: favoriteStore)
                    .id(account.id)
            }
        case .addAccount(let provider):
            AddAccountView(provider: provider, accountStore: accountStore) { newAccount in
                selection = .account(newAccount.id)
            }
            .id(provider)
        case .none:
            EmptyView()
        case .comingSoon(let provider):
            ComingSoonView(provider: provider)
        }
    }
}

// MARK: - Sidebar rows

private struct AccountRow: View {
    let account: Account
    /// Same color as this account's repo tiles in the popover.
    let tint: Color
    var body: some View {
        Label {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(account.displayName).lineLimit(1)
                    // Only worth the space for a self-hosted instance.
                    if !account.isCloud {
                        Text(account.host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Circle().fill(tint).frame(width: 7, height: 7)
                    .help("This account's color in the menu bar repo list")
            }
        } icon: {
            Avatar(account: account, size: 18)
        }
    }
}

private struct ProviderRow: View {
    let provider: ProviderKind
    var isComingSoon = false

    var body: some View {
        Label {
            Text(provider.displayName)
                .foregroundStyle(isComingSoon ? .secondary : .primary)
        } icon: {
            ProviderLogoView(provider: provider, size: 16)
        }
        .badge(isComingSoon ? Text("Soon") : nil)
    }
}

/// Brand marks from Assets.xcassets (Simple Icons, see NOTICE.md) as template
/// images: GitHub's follows the label color, the others keep brand colors.
extension ProviderKind {
    var logoAssetName: String { "logo-\(rawValue)" }

    var logoTint: Color {
        switch self {
        case .github: return .primary
        case .gitlab: return Color(hex: 0xFC6D26)
        case .bitbucket: return Color(hex: 0x2684FF)
        }
    }
}

struct ProviderLogoView: View {
    let provider: ProviderKind
    let size: CGFloat

    var body: some View {
        Image(provider.logoAssetName)
            .resizable()
            .scaledToFit()
            .foregroundStyle(provider.logoTint)
            .frame(width: size, height: size)
    }
}

/// The account's avatar, or its initials when there's none or it can't be
/// loaded — e.g. a private self-hosted GitLab, which serves uploaded avatars
/// only to signed-in browser sessions (it refuses access tokens on
/// `/uploads`, and its API has no avatar-bytes route; verified on 19.5).
///
/// Loaded through the shared session image cache rather than `AsyncImage`:
/// sidebar rows are rebuilt on selection and account changes, and each
/// rebuild cancelled `AsyncImage`'s load, which then stuck on its failure
/// phase (initials) instead of retrying. The cache fetches once per URL and
/// every row and the account header reuse it.
private struct Avatar: View {
    let account: Account
    let size: CGFloat

    private var images: MarkdownImageCache { .shared }

    var body: some View {
        Group {
            if let url = account.avatarURL, let image = images.image(for: url) {
                Image(nsImage: image).resizable().scaledToFill()
            } else if let url = account.avatarURL, !images.hasFailed(url) {
                Circle().fill(.quaternary)
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: account.avatarURL) {
            if let url = account.avatarURL { images.load(url) }
        }
    }

    private var initials: some View {
        let words = account.displayName.split(whereSeparator: { " -_.".contains($0) })
        let letters = (words.count >= 2 ? [words[0], words[words.count - 1]] : Array(words.prefix(1)))
            .compactMap(\.first).map { String($0).uppercased() }.joined()
        return Circle()
            .fill(Color.accentColor.gradient)
            .overlay {
                Text(letters.isEmpty ? "?" : letters)
                    .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
    }
}

/// "Cloud · github.com" / "Self-hosted · github.example.com".
private struct HostingBadge: View {
    let account: Account

    var body: some View {
        Label {
            Text(account.isCloud ? "Cloud · \(account.host)" : "Self-hosted · \(account.host)")
        } icon: {
            Image(systemName: account.isCloud ? "cloud" : "server.rack")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(.quaternary))
        .help(account.isCloud ? account.provider.cloudName : account.provider.selfHostedName)
    }
}

/// A provider without a module yet — laid out like General: titled sections
/// of labelled rows, each with an explanatory footer.
private struct ComingSoonView: View {
    let provider: ProviderKind

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    Text("Coming soon").foregroundStyle(.secondary)
                }
            } header: {
                Text("Support")
            } footer: {
                Text("gitbar can't connect \(provider.displayName) accounts yet. Once it can, they'll appear here and in the menu just like GitHub's.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Cloud", value: "\(provider.cloudName) · \(provider.defaultHost)")
                LabeledContent("Self-hosted", value: provider.selfHostedName)
            } header: {
                Text("Hosting")
            } footer: {
                Text("Both the hosted service and your organization's own instance will be supported.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(provider.displayName)
        // Every detail screen needs a toolbar item: with none, SwiftUI drops
        // the window's toolbar and the traffic lights leave the sidebar.
        .toolbar {
            ToolbarItem {
                Button("Open \(provider.displayName)", systemImage: "safari") {
                    if let url = URL(string: "https://\(provider.defaultHost)") { NSWorkspace.shared.open(url) }
                }
                .help("Open \(provider.defaultHost) in your browser")
            }
        }
    }
}

// MARK: - Add account

private struct AddAccountView: View {
    let provider: ProviderKind
    @ObservedObject var accountStore: AccountStore
    var onAdded: (Account) -> Void

    private enum Hosting: Hashable { case cloud, selfHosted }

    @State private var hosting: Hosting = .cloud
    /// Only used — and required — when self-hosted.
    @State private var host: String = ""
    @State private var token: String = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var resolvedHost: String {
        hosting == .cloud ? provider.defaultHost : provider.normalizeHost(trimmedHost)
    }

    private var canConnect: Bool {
        !token.isEmpty && (hosting == .cloud || !trimmedHost.isEmpty)
    }

    /// Links the token page on whichever host is entered.
    private var footer: AttributedString {
        var text = provider.tokenRequirements
        if let url = provider.tokenHelpURL(host: resolvedHost) {
            let label = url.host.map { $0 + url.path } ?? url.absoluteString
            text += " Generate one at [\(label)](\(url.absoluteString))."
        }
        text += " Already-connected accounts stay put — this just adds another."
        return (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }

    var body: some View {
        Form {
            Section {
                Picker("Hosting", selection: $hosting) {
                    Text("Cloud").tag(Hosting.cloud)
                    Text("Self-hosted").tag(Hosting.selfHosted)
                }
                .pickerStyle(.segmented)
                .disabled(isConnecting)

                if hosting == .selfHosted {
                    TextField("Server", text: $host, prompt: Text(provider.selfHostedExample))
                        .disabled(isConnecting)
                } else {
                    LabeledContent("Server", value: provider.defaultHost)
                }
            } header: {
                Text("Connect a \(provider.displayName) account")
            } footer: {
                Text(hosting == .cloud
                     ? "\(provider.cloudName) — the hosted service at \(provider.defaultHost)."
                     : "\(provider.selfHostedName) — your organization's own instance. Enter its address, e.g. \(provider.selfHostedExample).")
                    .foregroundStyle(.secondary)
            }

            Section {
                SecureField("Token", text: $token, prompt: Text(provider.tokenPlaceholder))
                    .disabled(isConnecting)
                    .onSubmit(connect)
            } footer: {
                Text(footer)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Add \(provider.displayName) Account")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isConnecting {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Connect", action: connect)
                        .disabled(!canConnect)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func connect() {
        guard canConnect, !isConnecting else { return }
        errorMessage = nil
        isConnecting = true
        let tokenToTry = token
        let hostToTry = resolvedHost
        Task {
            do {
                let account = try await accountStore.addAccount(provider: provider, host: hostToTry, token: tokenToTry)
                token = ""
                onAdded(account)
            } catch {
                errorMessage = error.localizedDescription
            }
            isConnecting = false
        }
    }
}

// MARK: - One connected account: its info + its own repo picker

private struct AccountDetailView: View {
    let account: Account
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var favoriteStore: FavoriteRepoStore

    @State private var repos: [RemoteRepo] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var toast: String?
    @State private var toastDismissal: Task<Void, Never>?
    @State private var isReplacingToken = false
    /// The provider refused the stored token (expired or revoked).
    @State private var tokenRejected = false

    private var filteredRepos: [RemoteRepo] {
        guard !searchText.isEmpty else { return repos }
        return repos.filter { $0.path.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        Form {
            Section {
                accountHeader
            }

            Section {
                LabeledContent("Color") {
                    AccountColorPicker(selection: Binding(
                        get: { accountStore.color(for: account.id) },
                        set: { accountStore.setColor($0, for: account.id) }))
                }
            } header: {
                Text("Appearance")
            } footer: {
                Text("Tints this account's repos in the menu bar list, so you can tell accounts apart at a glance.")
                    .foregroundStyle(.secondary)
            }

            TokenAccessSection(account: account, accountStore: accountStore,
                               isRejected: tokenRejected, onReplace: { isReplacingToken = true })

            Section {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
                if repos.isEmpty, isLoading {
                    HStack {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Spacer()
                    }
                } else if !searchText.isEmpty, filteredRepos.isEmpty {
                    Text("No repositories match \u{201C}\(searchText)\u{201D}.")
                        .foregroundStyle(.secondary)
                }
                ForEach(filteredRepos) { repo in
                    Toggle(isOn: Binding(
                        get: { favoriteStore.isFavorite(repo.path, for: account.id) },
                        set: { _ in favoriteStore.toggle(repo.path, for: account.id) }
                    )) {
                        HStack(spacing: 6) {
                            Text(repo.path)
                            if repo.isPrivate {
                                Image(systemName: "lock.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("Favorite Repositories")
            } footer: {
                Text("Favorited repos from @\(account.login) show up in the menu bar popover.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(account.displayName)
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search repositories")
        .toolbar {
            ToolbarItem {
                Button("Replace Token", systemImage: "key") { isReplacingToken = true }
                    .help("Replace this account's access token")
            }
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { refresh(announce: true) }
                    .disabled(isLoading)
                    .help("Reload repositories")
            }
        }
        .sheet(isPresented: $isReplacingToken) {
            ReplaceTokenSheet(account: account, accountStore: accountStore) {
                tokenRejected = false
                showToast("Token updated")
                refresh()
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .floatingCapsule()
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            if repos.isEmpty { refresh() }
        }
        .onDisappear { toastDismissal?.cancel() }
    }

    private func showToast(_ message: String) {
        toastDismissal?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { toast = message }
        toastDismissal = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { toast = nil }
        }
    }

    private var accountHeader: some View {
        HStack(spacing: 12) {
            Avatar(account: account, size: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName)
                    .font(.headline)
                Text("@\(account.login)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HostingBadge(account: account)
                    .padding(.top, 2)
            }

            Spacer()

            Button("Disconnect", role: .destructive) {
                favoriteStore.clearFavorites(for: account.id)
                accountStore.removeAccount(account)
            }
        }
    }

    /// Only the toolbar button announces; the silent first load shows no toast.
    private func refresh(announce: Bool = false) {
        errorMessage = nil
        isLoading = true
        Task {
            do {
                repos = try await accountStore.repositories(for: account)
                tokenRejected = false
                if announce {
                    showToast("Refreshed \(repos.count) repositories")
                }
            } catch ProviderError.invalidToken {
                tokenRejected = true
                errorMessage = "\(account.provider.displayName) rejected this account's token."
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}

// MARK: - Replace token

/// Swaps an expired or revoked token without disconnecting — favorites,
/// color and settings stay. `AccountStore.replaceToken` checks the new token
/// signs in as the same user before storing it.
private struct ReplaceTokenSheet: View {
    let account: Account
    @ObservedObject var accountStore: AccountStore
    var onReplaced: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var trimmedToken: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var footer: AttributedString {
        var text = account.provider.tokenRequirements
        if let url = account.provider.tokenHelpURL(host: account.host) {
            let label = url.host.map { $0 + url.path } ?? url.absoluteString
            text += " Generate one at [\(label)](\(url.absoluteString))."
        }
        text += " It must belong to @\(account.login); your favorites and settings are kept."
        return (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Account", value: "@\(account.login)")
                    LabeledContent("Server", value: account.host)
                    SecureField("New token", text: $token, prompt: Text(account.provider.tokenPlaceholder))
                        .disabled(isSaving)
                        .onSubmit(save)
                } header: {
                    Text("Replace Token")
                } footer: {
                    Text(footer)
                        .foregroundStyle(.secondary)
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                if isSaving {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Replace", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedToken.isEmpty || isSaving)
            }
            .controlSize(.large)
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
    }

    private func save() {
        guard !trimmedToken.isEmpty, !isSaving else { return }
        errorMessage = nil
        isSaving = true
        let newToken = trimmedToken
        Task {
            do {
                try await accountStore.replaceToken(for: account, with: newToken)
                onReplaced()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSaving = false
        }
    }
}

// MARK: - Account color

/// A row of color swatches, like System Settings' accent color picker —
/// a `Picker` can't show colored swatches (menu items draw monochrome).
private struct AccountColorPicker: View {
    @Binding var selection: AccountColor

    var body: some View {
        HStack(spacing: 7) {
            ForEach(AccountColor.allCases) { option in
                Button { selection = option } label: {
                    Circle()
                        .fill(option.color.gradient)
                        .frame(width: 16, height: 16)
                        .overlay {
                            if option == selection {
                                Circle().fill(.white).frame(width: 6, height: 6)
                            }
                        }
                        .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                        .padding(2)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(option.name)
                .accessibilityLabel(option.name)
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
    }
}

// MARK: - Token access

/// What this account's token can do, from `AccountStore.refreshAccess` —
/// checked when the account was added, re-checkable after editing scopes.
private struct TokenAccessSection: View {
    let account: Account
    @ObservedObject var accountStore: AccountStore
    var isRejected = false
    var onReplace: () -> Void = {}
    @State private var isChecking = false

    var body: some View {
        Section {
            if isRejected {
                HStack {
                    Label("Rejected — it may have expired or been revoked.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Replace Token…", action: onReplace)
                }
            }
            if let access = account.access {
                AccessRow(title: "Read repositories", level: access.readRepositories, note: access.notes["readRepositories"])
                AccessRow(title: "Review & create pull requests", level: access.writePullRequests, note: access.notes["writePullRequests"])
                AccessRow(title: "Notifications", level: access.notifications, note: access.notes["notifications"])
            } else {
                Text(isChecking ? "Checking…" : "Not checked yet.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("Token access")
                Spacer()
                if isChecking {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Re-check") { recheck() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
        } footer: {
            if let access = account.access {
                Text(access.scopes.isEmpty ? access.tokenKind : "\(access.tokenKind) · scopes: \(access.scopes.joined(separator: ", "))")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: account.id) {
            if account.access == nil { recheck() }
        }
    }

    private func recheck() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            await accountStore.refreshAccess(for: account)
            isChecking = false
        }
    }
}

private struct AccessRow: View {
    let title: String
    let level: TokenAccess.Level
    let note: String?

    var body: some View {
        LabeledContent {
            switch level {
            case .yes: Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .no: Label("Not allowed", systemImage: "xmark.circle.fill").foregroundStyle(.red)
            case .unknown: Label("Depends", systemImage: "questionmark.circle.fill").foregroundStyle(.orange)
            }
        } label: {
            Text(title)
            if let note { Text(note) }
        }
        .labelStyle(.titleAndIcon)
    }
}
