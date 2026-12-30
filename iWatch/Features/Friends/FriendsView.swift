import SwiftUI

struct FriendsView: View {
    @Environment(AppContainer.self) private var container
    let account: AccountSession
    var initialTarget: FriendsRequestTarget?

    var body: some View {
        Group {
            if let model = account.friendsPresentationModel {
                FriendsListView(model: model, initialTarget: initialTarget, account: account)
                    .id(model.owner)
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
    let model: FriendsScreenModel
    let initialTarget: FriendsRequestTarget?
    let account: AccountSession

    @State private var addPresentation: AddPresentation?
    @State private var showAccountSetup = false
    @State private var didPresentInvite = false
    @State private var pendingAction: FriendAction?
    @State private var showBlockedPeople = false

    private struct AddPresentation: Identifiable {
        let id = UUID()
        let target: FriendsRequestTarget?
    }

    private enum FriendAction: Identifiable {
        case accept(FriendConnection), remove(FriendConnection), block(FriendConnection)

        var id: UUID {
            switch self {
            case let .accept(connection), let .remove(connection), let .block(connection): connection.id
            }
        }
    }

    private var showsEmptyState: Bool {
        model.didLoad && model.connectionsVerified && model.ownCard != nil && model.connections.isEmpty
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
                        .disabled(model.isPerformingAction)
                }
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
            if let error = model.error, addPresentation == nil {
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
        }
        .listStyle(.insetGrouped)
    }

    var body: some View {
        Group {
            if !model.isCurrent {
                ContentUnavailableView("Sign in to use Friends", systemImage: "person.2")
            } else if showsEmptyState { emptyState }
            else if !model.didLoad && model.error == nil {
                ProgressView("Loading Friends…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("friends-loading")
            } else { friendsList }
        }
        .toolbar {
            if model.isCurrent, model.ownCard != nil, model.connectionsVerified {
                ToolbarItem(placement: .secondaryAction) {
                    Button("Blocked People", systemImage: "nosign") { showBlockedPeople = true }
                        .accessibilityIdentifier("friends-blocked-people")
                        .disabled(model.isPerformingAction)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { presentAdd() } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Friend")
                    .accessibilityValue(model.isPerformingAction ? "In Progress" : "")
                    .accessibilityIdentifier("friends-add")
                    .disabled(model.isPerformingAction)
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refresh()
        }
        .refreshable { await refresh() }
        .sheet(item: $addPresentation, onDismiss: { Task { await refresh() } }) { presentation in
            AddFriendView(model: model, initialTarget: presentation.target)
        }
        .sheet(isPresented: $showBlockedPeople, onDismiss: { Task { await refresh() } }) {
            BlockedPeopleView(model: model)
        }
        .sheet(isPresented: $showAccountSetup, onDismiss: {
            Task { await refresh() }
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
            case let .block(connection):
                Alert(title: Text("Block @\(connection.handle)?"),
                      message: Text("Your friendship or request will be removed. Neither of you will be able to see the other’s watch history or find each other through Friends. Unblocking won’t restore the friendship."),
                      primaryButton: .destructive(Text("Block")) {
                          Task { if await model.block(connection.handle, person: connection.personID) { await refresh() } }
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
            .contextMenu {
                Button("Block", systemImage: "nosign", role: .destructive) { pendingAction = .block(connection) }
                    .disabled(model.isBusy)
            }
            .accessibilityAction(named: Text("Block")) { if !model.isBusy { pendingAction = .block(connection) } }
    }

    private func refresh() async {
        await model.refresh()
        showPendingInvite()
    }

    private func showPendingInvite() {
        guard model.isCurrent, initialTarget != nil, model.ownCard != nil, model.connectionsVerified,
              !model.isPerformingAction, !didPresentInvite else { return }
        didPresentInvite = true
        presentAdd(target: initialTarget)
    }

    private func presentAdd(target: FriendsRequestTarget? = nil) {
        guard model.isCurrent, model.connectionsVerified, model.ownCard != nil,
              !model.isPerformingAction else { return }
        addPresentation = AddPresentation(target: target)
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
            if !model.isCurrent || !model.ownCardVerified || model.ownCard?.id != card.id {
                ContentUnavailableView("Card Unavailable", systemImage: "ticket")
            } else if let url, let currentCard = model.ownCard {
                FriendsTicketView(displayName: currentCard.displayName, handle: currentCard.handle, avatar: avatar,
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

private struct BlockedPeopleView: View {
    let model: FriendsScreenModel
    @Environment(\.dismiss) private var dismiss
    @State private var people: [FriendCard] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var error: String?
    @State private var selected: FriendCard?
    @State private var workingPerson: UUID?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                        Button("Try Again") { Task { await refresh() } }.disabled(busy)
                    }
                }
                if !loaded && error == nil {
                    LoadingFriendRows()
                        .accessibilityIdentifier("friends-blocked-loading")
                } else if loaded && people.isEmpty && error == nil {
                    ContentUnavailableView("No Blocked People", systemImage: "nosign")
                }
                ForEach(people) { person in
                    VStack(alignment: .leading, spacing: AppSpacing.small) {
                        FriendIdentityRow(displayName: person.displayName, handle: person.handle)
                        if workingPerson == person.id {
                            ProgressView("Unblocking…")
                        } else {
                            Button("Unblock") { selected = person }
                                .accessibilityIdentifier("friends-unblock-" + person.handle)
                                .disabled(busy || model.isBusy)
                        }
                    }
                }
            }
            .navigationTitle("Blocked People")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) } }
            .task { await refresh() }
            .refreshable { await refresh() }
            .interactiveDismissDisabled(busy)
            .alert(item: $selected) { person in
                Alert(title: Text("Unblock @\(person.handle)?"),
                      message: Text("They can find you again if your discovery preference allows it, or by exact username. Your friendship won’t be restored."),
                      primaryButton: .default(Text("Unblock")) {
                          Task {
                              guard !busy else { return }
                              busy = true
                              workingPerson = person.id
                              let removed = await model.unblock(person.id)
                              workingPerson = nil
                              busy = false
                              if removed { await refresh() }
                              else { error = model.error }
                          }
                      }, secondaryButton: .cancel())
            }
        }
    }

    private func refresh() async {
        guard !busy, model.isCurrent else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let rows = try await model.blockedPeople()
            if model.isCurrent { people = rows; loaded = true }
        } catch {
            if model.isCurrent { people = []; loaded = false; self.error = "Blocked people couldn’t be loaded. Try again." }
        }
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
    @State private var searchTask: Task<Void, Never>?
    @State private var searchResults: [FriendCard] = []
    @State private var discovery: Bool?
    @State private var discoveryBusy = false
    @State private var discoverySaving = false
    @State private var discoveryError: String?
    @State private var lookupTarget: FriendsRequestTarget?
    @State private var isLookingUp = false
    @State private var emptyResult = false
    @State private var lookupError: String?
    @State private var actionError: String?
    @State private var confirmRequest = false
    @State private var confirmBlock = false
    @State private var sending = false
    @State private var blocking = false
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
                } else if !searchResults.isEmpty {
                    Section("Results") {
                        ForEach(searchResults) { person in
                            Button {
                                preview = RequestPreview(target: .handle(person.handle), card: person)
                            } label: {
                                FriendIdentityRow(displayName: person.displayName, handle: person.handle)
                            }
                            .accessibilityIdentifier("friends-candidate-" + person.handle)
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
                } else if !handle.isEmpty && lookupError == nil && FriendHandle.normalizedPrefix(handle) == nil {
                    Section {
                        Text("Enter a letter or number from a username.")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("friends-search-guidance")
                    }
                }
                if let preview {
                    Section {
                        Button("Block @\(preview.card.handle)", systemImage: "nosign", role: .destructive) {
                            confirmBlock = true
                        }
                        .accessibilityIdentifier("friends-block-preview")
                    }
                }
                if let lookupError {
                    Section {
                        Label(lookupError, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("friends-lookup-error")
                        Button("Try Again") {
                            if let lookupTarget { Task { await find(lookupTarget) } }
                            else { scheduleSearch(immediate: true) }
                        }
                        .disabled(model.isBusy || sending)
                    }
                }
                if let actionError {
                    Section {
                        Label(actionError, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    if let discovery {
                        Toggle("Allow username search", isOn: Binding(
                            get: { discovery },
                            set: { enabled in Task { await updateDiscovery(enabled) } }
                        ))
                        .disabled(discoveryBusy)
                        .accessibilityIdentifier("friends-discoverability")
                    } else if discoveryBusy {
                        ProgressView("Loading preference…")
                    }
                    if let discoveryError {
                        Label(discoveryError, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                        Button("Retry Preference") { Task { await loadDiscovery() } }
                            .disabled(discoveryBusy)
                    }
                } header: {
                    Text("Discoverability")
                } footer: {
                    Text("Allow other signed-in users to find you by typing part of your username. Anyone who knows your exact username can still find you.")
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
                    ProgressView(blocking ? "Blocking Account…" : "Sending Request…")
                        .accessibilityIdentifier(blocking ? "friends-block-progress" : "friends-request-progress")
                } else if model.isBusy && !isLookingUp {
                    ProgressView("Working…")
                }
            }
            .listStyle(.insetGrouped)
            .disabled(model.isBusy || sending)
            .searchable(text: $handle, placement: .navigationBarDrawer(displayMode: .always), prompt: "Username")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onChange(of: handle) { _, _ in scheduleSearch() }
            .onChange(of: invite) { _, _ in invalidatePreview() }
            .onDisappear { searchTask?.cancel(); lookupRevision = UUID() }
            .task { await loadDiscovery() }
            .navigationTitle("Add Friend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(sending || discoverySaving)
                }
            }
            .interactiveDismissDisabled(sending || discoverySaving)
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
            .alert("Block this account?", isPresented: $confirmBlock) {
                Button("Block", role: .destructive) {
                    guard let preview, model.isCurrent, !model.isBusy, !sending else { return }
                    sending = true
                    blocking = true
                    Task {
                        defer { sending = false; blocking = false }
                        if await model.block(preview.card.handle, person: preview.card.id) {
                            dismiss()
                        } else if model.isCurrent { actionError = model.error }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your friendship or request will be removed. Neither of you will be able to see the other’s watch history or find each other through Friends. Unblocking won’t restore the friendship.")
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
            .accessibilityIdentifier("friends-preview-send")
            .disabled(model.isBusy || sending)
    }

    private func invalidatePreview() {
        searchTask?.cancel()
        searchTask = nil
        lookupRevision = UUID()
        lookupTarget = nil
        lookupError = nil
        emptyResult = false
        preview = nil
        searchResults = []
        isLookingUp = false
        confirmRequest = false
        confirmBlock = false
    }

    private func scheduleSearch(immediate: Bool = false) {
        invalidatePreview()
        guard let prefix = FriendHandle.normalizedPrefix(handle), model.isCurrent, !sending else { return }
        let revision = UUID()
        lookupRevision = revision
        isLookingUp = true
        searchTask = Task {
            do {
                if !immediate { try await Task.sleep(for: .milliseconds(400)) }
                let people = try await model.search(prefix)
                guard model.isCurrent, lookupRevision == revision, !Task.isCancelled else { return }
                if people.count == 1, let person = people.first, person.handle == prefix {
                    preview = RequestPreview(target: .handle(person.handle), card: person)
                } else {
                    searchResults = people
                }
                emptyResult = people.isEmpty
                isLookingUp = false
            } catch {
                guard model.isCurrent, lookupRevision == revision, !Task.isCancelled else { return }
                lookupError = "The username couldn’t be searched. Try again shortly."
                isLookingUp = false
            }
        }
    }

    private func loadDiscovery() async {
        guard !discoveryBusy, model.isCurrent else { return }
        discoveryBusy = true
        defer { discoveryBusy = false }
        discoveryError = nil
        do {
            let enabled = try await model.discoverability()
            if model.isCurrent { discovery = enabled }
        } catch {
            if model.isCurrent { discoveryError = "Discovery preference couldn’t be loaded." }
        }
    }

    private func updateDiscovery(_ enabled: Bool) async {
        guard !discoveryBusy, model.isCurrent else { return }
        discoveryBusy = true
        discoverySaving = true
        defer { discoveryBusy = false; discoverySaving = false }
        discoveryError = nil
        do {
            let confirmed = try await model.setDiscoverability(enabled)
            if model.isCurrent { discovery = confirmed }
        } catch {
            if model.isCurrent {
                discovery = nil
                discoveryError = "Couldn’t verify the change. Reload your preference before trying again."
            }
        }
    }

    private func find(_ target: FriendsRequestTarget) async {
        guard model.isCurrent, !sending else { return }
        invalidatePreview()
        let revision = UUID()
        lookupRevision = revision
        lookupTarget = target
        isLookingUp = true
        defer { if lookupRevision == revision { isLookingUp = false } }
        lookupError = nil
        actionError = nil
        emptyResult = false
        preview = nil
        // A cold link can present while an active-scene refresh is still
        // settling. Keep the route pending rather than dropping it at isBusy.
        let ready = await model.prepareRequestPreview()
        guard model.isCurrent, lookupRevision == revision else { return }
        guard ready else {
            lookupError = "Friends couldn’t be verified. Try again."
            return
        }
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
