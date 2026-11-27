import SwiftUI
import OpenBookCore

/// One List owns scrolling; profile presentation and feed rows are never nested lists.
struct PostListView<Header: View, RefreshControl: View>: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var feed: PostFeed
    let title: String?
    let isRefreshingHeader: Bool
    let refreshHeader: (() async -> Bool)?
    let header: Header
    private let shadesPostRows: Bool
    private let refreshControl: (PostRefreshButton) -> RefreshControl

    init(source: PostSource, api: APIClient, title: String?, isRefreshingHeader: Bool = false, shadesPostRows: Bool = false,
         refreshHeader: (() async -> Bool)? = nil,
         @ViewBuilder refreshControl: @escaping (PostRefreshButton) -> RefreshControl = { (button: PostRefreshButton) -> PostRefreshButton in button },
         @ViewBuilder header: () -> Header) {
        _feed = State(initialValue: PostFeed(source: source, api: api))
        self.title = title; self.isRefreshingHeader = isRefreshingHeader
        self.refreshHeader = refreshHeader; self.header = header()
        self.shadesPostRows = shadesPostRows
        self.refreshControl = refreshControl
    }

    var body: some View {
        List {
            header
            Section {
                ForEach(visiblePosts) { post in
                    if shadesPostRows {
                        PostRow(post: post, centersActions: true)
                            .padding(.horizontal, 14)
                            .background(.primary.opacity(colorScheme == .dark ? 0.055 : 0.032),
                                        in: RoundedRectangle(cornerRadius: 16))
                            .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } else {
                        PostRow(post: post)
                    }
                }
            } header: {
                if let title { Text(title) }
            } footer: {
                if case .person = feed.source {
                    Text("Per i profili remoti l’elenco può essere incompleto.")
                }
            }
            if let message = feed.errorMessage {
                VStack(alignment: .leading, spacing: 12) {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    Button("Riprova") { Task { await load(reset: !feed.timeline.hasLoaded) } }
                    if feed.timeline.hasLoaded { Button("Ricarica dall’inizio") { Task { await refresh() } } }
                }.padding(.vertical, 8)
            } else if feed.timeline.hasLoaded && visiblePosts.isEmpty && !feed.timeline.hasNext {
                Text("Nessun post da mostrare.").foregroundStyle(.secondary)
            }
            if feed.timeline.hasNext && feed.errorMessage == nil {
                ProgressView("Altri post…").frame(maxWidth: .infinity)
                    .task(id: feed.timeline.nextPage) { await load(reset: false) }
            } else if feed.isLoading {
                HStack { Spacer(); ProgressView("Caricamento post…"); Spacer() }
            } else if feed.timeline.hasLoaded && !visiblePosts.isEmpty && feed.errorMessage == nil {
                Text("Hai raggiunto la fine dei post disponibili.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(shadesPostRows ? .hidden : .automatic)
        .background {
            if shadesPostRows { Color.primary.opacity(0.018).background(.background) }
        }
        .toolbar {
            ToolbarItem {
                refreshControl(PostRefreshButton(isDisabled: feed.isLoading || isRefreshingHeader, refresh: refresh))
            }
        }
        .task { if !feed.timeline.hasLoaded { await load(reset: true) } }
        .refreshable { await refresh() }
    }

    private var visiblePosts: [Post] { feed.timeline.posts.compactMap { store.management.current($0) } }

    private func refresh() async {
        guard !feed.isLoading, !isRefreshingHeader else { return }
        if let refreshHeader, (await refreshHeader()) == false { return }
        guard !Task.isCancelled else { return }
        await load(reset: true)
    }
    private func load(reset: Bool) async {
        let reactionRevision = store.likes.revision
        let announceRevision = store.announces.revision
        let managementRevision = store.management.revision
        let commentRevision = store.comments.revision
        if let page = await feed.load(reset: reset, credentials: { try await store.authorizedCredentials() }) {
            store.likes.ingest(page.posts, ifRevision: reactionRevision)
            store.announces.ingest(page.posts, ifRevision: announceRevision)
            store.management.ingest(page.posts, ifRevision: managementRevision)
            store.comments.ingestPosts(page.posts, ifRevision: commentRevision)
        }
    }
}

struct PostRefreshButton: View {
    let isDisabled: Bool
    let refresh: @MainActor () async -> Void

    var body: some View {
        Button("Aggiorna", systemImage: "arrow.clockwise") { Task { await refresh() } }
            .disabled(isDisabled)
    }
}
