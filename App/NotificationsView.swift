import SwiftUI
import OpenBookCore

struct NotificationBell: View {
    let count: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Image(systemName: "bell")
                .font(.body.weight(.medium))
                .frame(minWidth: 26, minHeight: 26)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text(count > 99 ? "99+" : count.formatted())
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Color(red: 0.78, green: 0.13, blue: 0.20), in: Capsule())
                            .fixedSize()
                            .offset(x: 8, y: -3)
                            .accessibilityHidden(true)
                    }
                }
        }
        .accessibilityLabel("Notifiche")
        .accessibilityValue(count == 1 ? "1 notifica non letta" : "\(count) notifiche non lette")
        .accessibilityIdentifier("notifications-button")
        .help("Notifiche")
    }
}

struct NotificationsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(AppNavigation.self) private var navigation
    @State private var opened = false

    private var inbox: NotificationInbox { store.notificationInbox }
    private var hasUnread: Bool {
        (inbox.unreadCount ?? 0) > 0 || inbox.pages.items.contains { !inbox.isRead($0) }
    }

    var body: some View {
        List {
            if let message = inbox.writeError {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(inbox.pages.items) { notification in
                let read = inbox.isRead(notification)
                let row = NotificationRow(notification: notification, read: read)
                Group {
                    if notification.notificationTarget != nil || !read {
                        Button { open(notification) } label: { row }
                            .buttonStyle(.plain)
                            .disabled(!read && inbox.isMarkingRead)
                            .accessibilityHint(notification.notificationTarget == nil ? "Segna come letta" : "Apre il dettaglio")
                    } else {
                        row
                    }
                }
                .listRowInsets(EdgeInsets(top: 3, leading: 14, bottom: 3, trailing: 14))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if inbox.pages.items.isEmpty && inbox.pages.hasLoaded && inbox.pages.errorMessage == nil {
                ContentUnavailableView("Nessuna notifica", systemImage: "bell")
            }
            if let status = inbox.pages.status, [404, 405, 410, 501].contains(status) {
                ContentUnavailableView {
                    Label("Notifiche non disponibili", systemImage: "bell.slash")
                } description: {
                    Text("Questa istanza non espone ancora le notifiche nell’app.")
                } actions: {
                    Button("Riprova") { Task { await load(true) } }
                }
            } else {
                CollectionPagingControls(pages: inbox.pages, load: load).disabled(inbox.isMarkingRead)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: FeedLayout.columnWidth)
        .frame(maxWidth: .infinity)
        .background(.background)
        .navigationTitle("Notifiche")
        .modifier(BackNavigation())
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Segna tutte come lette", systemImage: "checkmark.circle", action: markAll)
                    .disabled(inbox.isMarkingRead || inbox.pages.isLoading || !hasUnread)
                    .help("Segna tutte come lette")
            }
            ToolbarItem {
                PostRefreshButton(isDisabled: inbox.pages.isLoading || inbox.isMarkingRead) { await load(true) }
            }
        }
        .task {
            if !opened {
                await load(true)
                if !Task.isCancelled { opened = true }
            }
        }
        .refreshable { await load(true) }
    }

    private func load(_ reset: Bool) async {
        await inbox.load(reset: reset) { try await store.authorizedCredentials() }
    }

    private func open(_ notification: InboxNotification) {
        if !inbox.isRead(notification) {
            let session = store.sessionRevision
            Task {
                await inbox.markRead(notification) {
                    guard session == store.sessionRevision else { throw CancellationError() }
                    return try await store.authorizedCredentials()
                }
            }
        }
        switch notification.notificationTarget {
        case .post(let postID, let commentID?): navigation.path.append(.postComment(postID: postID, commentID: commentID))
        case .post(let postID, nil): navigation.path.append(.post(postID))
        case .person(let personID): navigation.path.append(.person(personID))
        case nil: break
        }
    }

    private func markAll() {
        let session = store.sessionRevision
        Task {
            await inbox.markAllRead {
                guard session == store.sessionRevision else { throw CancellationError() }
                return try await store.authorizedCredentials()
            }
        }
    }
}

struct NotificationRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let notification: InboxNotification
    let read: Bool

    private var glyph: String {
        switch notification.notificationType {
        case "like": "hand.thumbsup.fill"
        case "comment", "reply": "bubble.left.fill"
        case "share", "quote": "arrow.2.squarepath"
        case "mention": "at"
        case "newFollower", "followRequest", "followAccepted": "person.badge.plus"
        case "directMessage": "envelope.fill"
        case "collectionIncluded", "collectionInclusionDeclined": "bookmark.fill"
        default: "bell.fill"
        }
    }

    private var message: AttributedString {
        var text = AttributedString(notification.notificationMessage)
        if let name = notification.notificationActor?.personName, !name.isEmpty, let range = text.range(of: name) {
            text[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        HStack(alignment: .top, spacing: 12) {
            if let actor = notification.notificationActor {
                Avatar(url: actor.personAvatar, size: 40)
            } else {
                Image(systemName: glyph)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 40, height: 40)
                    .background(.tint.opacity(0.10), in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(message)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                if let created = notification.notificationCreatedAt, let date = PostTimestamp.date(from: created) {
                    HStack(spacing: 5) {
                        if notification.notificationActor != nil {
                            Image(systemName: glyph)
                                .foregroundStyle(read ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                                .accessibilityHidden(true)
                        }
                        PostDateText(date: date)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                if !read { Circle().fill(.tint).frame(width: 6, height: 6) }
                if notification.notificationTarget != nil {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 40)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(minHeight: 62)
        .background {
            if read { shape.fill(.primary.opacity(0.025)) }
            else { shape.fill(.tint.opacity(colorScheme == .dark ? 0.17 : 0.085)) }
        }
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityValue(read ? "Letta" : "Non letta")
    }
}
