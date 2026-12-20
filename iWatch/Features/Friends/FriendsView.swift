import SwiftUI

struct FriendsView: View {
    @Environment(AppContainer.self) private var container
    let account: AccountSession
    var initialTarget: FriendsRequestTarget?

    var body: some View {
        Group {
            if let owner = account.userID, let service = account.friendsService {
                FriendsListView(model: FriendsScreenModel(account: account, service: service, owner: owner),
                                initialTarget: initialTarget, avatar: account.photo)
                    .id(owner)
            } else {
                ContentUnavailableView("Sign in to use Friends", systemImage: "person.2")
            }
        }
        .navigationTitle("Friends")
    }
}

private struct FriendsListView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State var model: FriendsScreenModel
    let initialTarget: FriendsRequestTarget?
    let avatar: Data?

    @State private var handle = ""
    @State private var showAdd = false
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

    var body: some View {
        List {
            if model.ownCard == nil, model.didLoad, model.error == nil {
                Section {
                    TextField("Username", text: $handle)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("friends-claim-handle")
                    Button("Save Username") { Task { await claimHandle() } }
                        .disabled(FriendHandle.normalized(handle) == nil || model.isBusy)
                } header: { Text("Choose a Username") }
                footer: { Text("Friends can find you by this unique username. Your display name stays the same.") }
            }
            if let ownCard = model.ownCard {
                Section {
                    LabeledContent("Your Username", value: "@\(ownCard.handle)")
                    NavigationLink {
                        FriendsTicketDestination(model: model, card: ownCard, avatar: avatar)
                    } label: {
                        Label("My iWatch Card", systemImage: "ticket")
                    }
                    .accessibilityIdentifier("friends-ticket")
                    Button("Add Friend", systemImage: "person.badge.plus") { showAdd = true }
                        .accessibilityIdentifier("friends-add")
                }
            }
            if let error = model.error, !showAdd {
                Section {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                    Button("Try Again") { Task { await refresh() } }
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
            if model.didLoad && model.ownCard != nil && model.connections.isEmpty && model.error == nil {
                Section {
                    ContentUnavailableView("No Friends Yet", systemImage: "person.2",
                                           description: Text("Send a request to see each other’s watch history."))
                }
            } else if !model.didLoad && model.error == nil {
                ProgressView("Loading Friends…")
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refresh()
            showPendingInvite()
        }
        .refreshable { await refresh() }
        .sheet(isPresented: $showAdd, onDismiss: { Task { await refresh() } }) {
            AddFriendView(model: model, initialTarget: didPresentInvite ? initialTarget : nil)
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
            Section(label) {
                ForEach(connections) { connection in
                    switch direction {
                    case .incoming:
                        VStack(alignment: .leading) {
                            person(connection)
                            ViewThatFits {
                                HStack { incomingActions(connection) }
                                VStack(alignment: .leading) { incomingActions(connection) }
                            }
                        }
                    case .outgoing:
                        HStack {
                            person(connection)
                            Spacer()
                            Button("Cancel") { pendingAction = .remove(connection) }
                                .buttonStyle(.borderless)
                        }
                    case .friend:
                        NavigationLink {
                            FriendHistoryView(model: model, connection: connection, onRemoved: refresh)
                        } label: {
                            person(connection)
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) { pendingAction = .remove(connection) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func incomingActions(_ connection: FriendConnection) -> some View {
        Button("Accept") { pendingAction = .accept(connection) }
            .buttonStyle(.borderedProminent)
        Button("Decline", role: .destructive) {
            Task { if await model.respond(connection, accept: false) { await refresh() } }
        }
        .buttonStyle(.bordered)
    }

    private func person(_ connection: FriendConnection) -> some View {
        VStack(alignment: .leading) {
            Text(connection.displayName).font(.headline)
            Text("@\(connection.handle)").font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func refresh() async {
        await model.refresh()
    }

    private func claimHandle() async {
        await model.setHandle(handle)
        showPendingInvite()
    }

    private func showPendingInvite() {
        guard initialTarget != nil, model.ownCard != nil, !didPresentInvite else { return }
        didPresentInvite = true
        showAdd = true
    }
}

private struct FriendsTicketDestination: View {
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
    @State private var match: FriendCard?
    @State private var target: FriendsRequestTarget?
    @State private var emptyResult = false
    @State private var confirmRequest = false
    @State private var showScanner = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Invite") {
                    Button("Scan iWatch Card", systemImage: "qrcode.viewfinder") { showScanner = true }
                        .accessibilityIdentifier("friends-scan-card")
                    if let shareText {
                        ShareLink(item: shareText) { Label("Share Invite", systemImage: "square.and.arrow.up") }
                    } else {
                        Button("Create Invite", systemImage: "link") {
                            Task {
                                guard let invite = await model.invite(), let url = invite.url else { return }
                                shareText = "Add me on iWatch: \(url.absoluteString)\nIf the link doesn’t open iWatch, use invite code \(invite.token) in Friends."
                            }
                        }
                    }
                    TextField("Invite Link, Code, or Card Link", text: $invite)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Open Invite") {
                        if let target = FriendsRequestTarget.link(invite) {
                            Task { await find(target) }
                        }
                    }
                    .disabled(FriendsRequestTarget.link(invite) == nil)
                }
                Section("Find by Username") {
                    TextField("@username", text: $handle)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("friends-lookup-handle")
                    Button("Find") {
                        if let handle = FriendHandle.normalized(handle) { Task { await find(.handle(handle)) } }
                    }
                    .disabled(FriendHandle.normalized(handle) == nil)
                }
                if let match {
                    Section("Result") {
                        VStack(alignment: .leading) {
                            Text(match.displayName).font(.headline)
                            Text("@\(match.handle)").foregroundStyle(.secondary)
                        }
                        Button("Send Request") { confirmRequest = true }
                    }
                } else if emptyResult {
                    Text("No match. Check the username or request a new invite.").foregroundStyle(.secondary)
                }
                if let error = model.error { Text(error).foregroundStyle(.secondary) }
            }
            .disabled(model.isBusy)
            .navigationTitle("Add Friend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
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
                    guard let target, let match else { return }
                    Task { if await model.request(target, matching: match.id) { dismiss() } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Once they accept, you’ll both be able to see each other’s existing and future recent watches.")
            }
        }
    }

    private func find(_ target: FriendsRequestTarget) async {
        self.target = nil
        emptyResult = false
        match = nil
        if let person = await model.find(target) {
            self.target = target
            match = person
        } else if model.error == nil {
            emptyResult = true
        }
    }
}
