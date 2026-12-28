import SwiftUI

struct FriendsView: View {
    @Environment(AppContainer.self) private var container
    let account: AccountSession
    var initialTarget: FriendsRequestTarget?

    var body: some View {
        Group {
            if let owner = account.userID, let service = account.friendsService {
                FriendsListView(model: FriendsScreenModel(account: account, service: service, owner: owner),
                                initialTarget: initialTarget, account: account)
                    .id(owner)
            } else {
                ContentUnavailableView("Sign in to use Friends", systemImage: "person.2")
            }
        }
        .navigationTitle("Friends")
        .navigationBarTitleDisplayMode(.large)
    }
}

private struct FriendsListView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State var model: FriendsScreenModel
    let initialTarget: FriendsRequestTarget?
    let account: AccountSession

    @State private var showAdd = false
    @State private var addTarget: FriendsRequestTarget?
    @State private var showAccountSetup = false
    @State private var didPresentInvite = false
    @State private var pendingAction: FriendAction?

    private enum FriendAction: Identifiable {
        case accept(FriendConnection), remove(FriendConnection)

        var id: UUID {
            switch self {
            case let .accept(connection), let .remove(connection): connection.id
            }
        }
    }

    private var showsEmptyState: Bool {
        model.didLoad && model.ownCard != nil && model.connections.isEmpty
            && model.error == nil && !model.historySyncFailed
    }

    private var emptyState: some View {
        GeometryReader { geometry in
            ScrollView {
                ContentUnavailableView {
                    Label("No Friends Yet", systemImage: "person.2")
                } description: {
                    Text("Send a request to see each other’s watch history.")
                } actions: {
                    Button("Add Friend") { presentAdd() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("friends-empty-add")
                        .disabled(model.isBusy)
                }
                .accessibilityIdentifier("friends-empty-panel")
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }

    private var friendsList: some View {
        List {
            if model.ownCard == nil, model.didLoad, model.error == nil {
                Section {
                    Button { showAccountSetup = true } label: { Label("Set Up Username in Account", systemImage: "person.crop.circle") }
                } header: { Text("Username Required") }
                footer: { Text("Choose a username in Account → Edit before sending or accepting requests.") }
            }
            if let error = model.error, !showAdd {
                Section {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                    Button("Try Again") { Task { await refresh() } }
                        .disabled(model.isBusy)
                }
            }
            if model.historySyncFailed {
                Section {
                    Text("Your watch history couldn’t be updated. Pull down to try again.")
                        .foregroundStyle(.secondary)
                }
            }
            rows(.incoming, label: "Requests")
            rows(.outgoing, label: "Sent")
            rows(.friend, label: "Friends")
            if !model.didLoad && model.error == nil {
                LoadingFriendRows()
                    .accessibilityIdentifier("friends-loading")
            }
        }
        .listStyle(.insetGrouped)
    }

    var body: some View {
        Group {
            if showsEmptyState { emptyState }
            else { friendsList }
        }
        .toolbar {
            if model.ownCard != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button { presentAdd() } label: {
                        if model.isBusy { ProgressView() }
                        else { Image(systemName: "plus") }
                    }
                    .accessibilityLabel("Add Friend")
                    .accessibilityValue(model.isBusy ? "In Progress" : "")
                    .accessibilityIdentifier("friends-add")
                    .disabled(model.isBusy)
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refresh()
            showPendingInvite()
        }
        .refreshable { await refresh() }
        .sheet(isPresented: $showAdd, onDismiss: { Task { await refresh() } }) {
            AddFriendView(model: model, initialTarget: addTarget)
        }
        .sheet(isPresented: $showAccountSetup, onDismiss: {
            Task { await refresh(); showPendingInvite() }
        }) {
            NavigationStack {
                AccountView(account: account)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showAccountSetup = false }
                        }
                    }
            }
        }
        .alert(item: $pendingAction) { action in
            switch action {
            case let .accept(connection):
                Alert(title: Text("Accept \(connection.displayName)?"),
                      message: Text("You’ll both be able to see each other’s existing and future recent watches."),
                      primaryButton: .default(Text("Accept")) {
                          Task { if await model.respond(connection, accept: true) { await refresh() } }
                      }, secondaryButton: .cancel())
            case let .remove(connection):
                Alert(title: Text(connection.direction == .friend ? "Remove \(connection.displayName)?" : "Cancel request?"),
                      message: Text(connection.direction == .friend
                                    ? "Neither of you will be able to see the other’s watch history."
                                    : "They won’t be able to accept this request."),
                      primaryButton: .destructive(Text(connection.direction == .friend ? "Remove Friend" : "Cancel Request")) {
                          Task { if await model.remove(connection) { await refresh() } }
                      }, secondaryButton: .cancel(Text("Keep")))
            }
        }
    }

    @ViewBuilder
    private func rows(_ direction: FriendConnection.Direction, label: String) -> some View {
        let connections = model.connections.filter { $0.direction == direction }
        if !connections.isEmpty {
            Section {
                ForEach(connections) { connection in
                    switch direction {
                    case .incoming:
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                person(connection)
                                Spacer(minLength: AppSpacing.small)
                                incomingActions(connection)
                            }
                            VStack(alignment: .leading, spacing: AppSpacing.small) {
                                person(connection)
                                HStack { incomingActions(connection) }
                            }
                            VStack(alignment: .leading, spacing: AppSpacing.small) {
                                person(connection)
                                incomingActions(connection)
                            }
                        }
                        .disabled(model.isBusy)
                    case .outgoing:
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                person(connection).accessibilityIdentifier("friends-sent-\(connection.handle)")
                                Spacer()
                                cancelRequest(connection)
                            }
                            VStack(alignment: .leading, spacing: AppSpacing.small) {
                                person(connection).accessibilityIdentifier("friends-sent-\(connection.handle)")
                                cancelRequest(connection)
                            }
                        }
                        .disabled(model.isBusy)
                    case .friend:
                        NavigationLink {
                            FriendHistoryView(model: model, connection: connection, onRemoved: refresh)
                        } label: {
                            person(connection)
                        }
                        .disabled(model.isBusy)
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Remove", role: .destructive) { pendingAction = .remove(connection) }
                                .disabled(model.isBusy)
                        }
                    }
                }
            } header: {
                if direction != .friend || model.connections.contains(where: { $0.direction != .friend }) {
                    Text(label)
                }
            }
        }
    }

    @ViewBuilder
    private func incomingActions(_ connection: FriendConnection) -> some View {
        Button("Accept") { pendingAction = .accept(connection) }
            .buttonStyle(.borderedProminent)
            .disabled(model.ownCard == nil || model.isBusy)
        Button("Decline", role: .destructive) {
            Task { if await model.respond(connection, accept: false) { await refresh() } }
        }
        .buttonStyle(.bordered)
        .disabled(model.isBusy)
    }

    private func cancelRequest(_ connection: FriendConnection) -> some View {
        Button("Cancel") { pendingAction = .remove(connection) }
            .buttonStyle(.borderless)
    }

    private func person(_ connection: FriendConnection) -> some View {
        FriendIdentityRow(displayName: connection.displayName, handle: connection.handle)
            .accessibilityElement(children: .combine)
    }

    private func refresh() async {
        await model.refresh()
    }

    private func showPendingInvite() {
        guard initialTarget != nil, model.ownCard != nil, !didPresentInvite else { return }
        didPresentInvite = true
        presentAdd(target: initialTarget)
    }

    private func presentAdd(target: FriendsRequestTarget? = nil) {
        addTarget = target
        showAdd = true
    }
}

/// Local presentation only: friends expose a display name and handle, not a photo.
nonisolated enum FriendIdentity {
    static func initials(displayName: String, handle: String) -> String {
        let words = displayName.split(whereSeparator: \.isWhitespace)
        let initials = words.prefix(2).compactMap(\.first).map(String.init).joined()
        if !initials.isEmpty { return initials.uppercased() }
        return handle.first.map { String($0).uppercased() } ?? "?"
    }
}

struct FriendIdentityRow: View {
    let displayName: String
    let handle: String
    var size: CGFloat = 44

    var body: some View {
        HStack(spacing: AppSpacing.medium) {
            Text(FriendIdentity.initials(displayName: displayName, handle: handle))
                .font(.system(size: size * 0.34, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.accentColor)
                .frame(width: size, height: size)
                .background(Color.accentColor.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                Text(displayName).font(.headline)
                Text("@\(handle)").font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct FriendsTicketDestination: View {
    let model: FriendsScreenModel
    let card: FriendCard
    let avatar: Data?
    @State private var url: URL?
    @State private var failed = false

    var body: some View {
        Group {
            if let url {
                FriendsTicketView(displayName: card.displayName, handle: card.handle, avatar: avatar,
                                  cardURL: url) {
                    guard let updated = await model.card(regenerate: true)?.url else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    return updated
                }
            } else if failed {
                ContentUnavailableView {
                    Label("Card Unavailable", systemImage: "ticket")
                } description: {
                    Text("Check your connection and try again.")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Card…")
            }
        }
        .navigationTitle("My iWatch Card")
        .task { await load() }
    }

    private func load() async {
        failed = false
        let loaded = await model.card()?.url
        guard !Task.isCancelled else { return }
        url = loaded
        failed = loaded == nil
    }
}

private struct AddFriendView: View {
    let model: FriendsScreenModel
    let initialTarget: FriendsRequestTarget?
    @Environment(\.dismiss) private var dismiss
    @State private var handle = ""
    @State private var invite = ""
    @State private var shareText: String?
    @State private var preview: RequestPreview?
    @State private var lookupRevision = UUID()
    @State private var lookupTarget: FriendsRequestTarget?
    @State private var isLookingUp = false
    @State private var emptyResult = false
    @State private var lookupError: String?
    @State private var actionError: String?
    @State private var confirmRequest = false
    @State private var sending = false
    @State private var showScanner = false

    private struct RequestPreview {
        let target: FriendsRequestTarget
        let card: FriendCard
    }

    var body: some View {
        NavigationStack {
            List {
                if let preview {
                    Section("Result") {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                identity(preview)
                                Spacer(minLength: AppSpacing.small)
                                requestButton
                            }
                            VStack(alignment: .leading, spacing: AppSpacing.small) {
                                identity(preview)
                                requestButton
                            }
                        }
                    }
                } else if isLookingUp {
                    Section {
                        ProgressView("Finding Friend…")
                            .accessibilityIdentifier("friends-lookup-progress")
                    }
                } else if emptyResult {
                    Section {
                        ContentUnavailableView("No Match", systemImage: "person.crop.circle.badge.questionmark",
                                               description: Text("Check the username or request a new invite."))
                            .accessibilityIdentifier("friends-no-match")
                    }
                } else if !handle.isEmpty && lookupError == nil {
                    Section {
                        Button("Find Username", systemImage: "magnifyingglass") { searchByUsername() }
                            .disabled(FriendHandle.normalized(handle) == nil || model.isBusy)
                    }
                }
                if let lookupError {
                    Section {
                        Label(lookupError, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("friends-lookup-error")
                        if let lookupTarget {
                            Button("Try Again") { Task { await find(lookupTarget) } }
                                .disabled(model.isBusy)
                        }
                    }
                }
                if let actionError {
                    Section {
                        Label(actionError, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Card & Invite") {
                    Button("Scan iWatch Card", systemImage: "qrcode.viewfinder") { showScanner = true }
                        .accessibilityIdentifier("friends-scan-card")
                    if let shareText {
                        ShareLink(item: shareText) { Label("Share Invite", systemImage: "square.and.arrow.up") }
                    } else {
                        Button("Create Invite", systemImage: "link") {
                            Task {
                                actionError = nil
                                guard let invite = await model.invite(), let url = invite.url else {
                                    if model.isCurrent { actionError = model.error }
                                    return
                                }
                                shareText = "Add me on iWatch: \(url.absoluteString)\nIf the link doesn’t open iWatch, use invite code \(invite.token) in Friends."
                            }
                        }
                    }
                }
                Section("Paste Link or Code") {
                    TextField("iWatch Link or Invite Code", text: $invite)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Preview Link") {
                        if let target = FriendsRequestTarget.link(invite) {
                            Task { await find(target) }
                        }
                    }
                    .disabled(FriendsRequestTarget.link(invite) == nil)
                }
                if sending {
                    ProgressView("Sending Request…")
                        .accessibilityIdentifier("friends-request-progress")
                } else if model.isBusy && !isLookingUp {
                    ProgressView("Working…")
                }
            }
            .listStyle(.insetGrouped)
            .disabled(model.isBusy || sending)
            .searchable(text: $handle, placement: .navigationBarDrawer(displayMode: .always), prompt: "Username")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(of: .search, searchByUsername)
            .onChange(of: handle) { _, _ in invalidatePreview() }
            .onChange(of: invite) { _, _ in invalidatePreview() }
            .navigationTitle("Add Friend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(sending)
                }
            }
            .interactiveDismissDisabled(sending)
            .task {
                guard let initialTarget else { return }
                await find(initialTarget)
            }
            .sheet(isPresented: $showScanner) {
                FriendsCodeScannerView { payload in
                    guard let route = FriendsRequestTarget.link(payload) else { return false }
                    Task { await find(route) }
                    return true
                }
            }
            .alert("Send Friend Request?", isPresented: $confirmRequest) {
                Button("Send Request") {
                    guard let preview, model.isCurrent, !model.isBusy, !sending else { return }
                    sending = true
                    actionError = nil
                    Task {
                        defer { sending = false }
                        if await model.request(preview.target, matching: preview.card.id) {
                            dismiss()
                        } else if model.isCurrent {
                            actionError = model.error
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Once they accept, you’ll both be able to see each other’s existing and future recent watches.")
            }
        }
    }

    private func identity(_ preview: RequestPreview) -> some View {
        FriendIdentityRow(displayName: preview.card.displayName, handle: preview.card.handle)
    }

    private var requestButton: some View {
        Button("Send Request") { confirmRequest = true }
            .buttonStyle(.borderedProminent)
            .disabled(model.isBusy || sending)
    }

    private func invalidatePreview() {
        lookupRevision = UUID()
        lookupTarget = nil
        lookupError = nil
        emptyResult = false
        preview = nil
    }

    private func searchByUsername() {
        guard let normalized = FriendHandle.normalized(handle), !model.isBusy else { return }
        Task {
            guard FriendHandle.normalized(handle) == normalized else { return }
            await find(.handle(normalized))
        }
    }

    private func find(_ target: FriendsRequestTarget) async {
        guard model.isCurrent, !model.isBusy, !sending else { return }
        let revision = UUID()
        lookupRevision = revision
        lookupTarget = target
        isLookingUp = true
        defer { isLookingUp = false }
        lookupError = nil
        actionError = nil
        emptyResult = false
        preview = nil
        let person = await model.find(target)
        guard model.isCurrent, lookupRevision == revision else { return }
        if let person {
            preview = RequestPreview(target: target, card: person)
        } else if let error = model.error {
            lookupError = error
        } else {
            emptyResult = true
        }
    }
}
