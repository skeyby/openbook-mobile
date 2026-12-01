import SwiftUI
import OpenBookCore

struct NewPostView: View {
    @EnvironmentObject private var store: AppStore
    @Bindable var composer: PostComposer
    let published: (PostCreation) -> Void
    let checkTimeline: () -> Void
    let close: () -> Void
    @State private var submitTask: Task<Void, Never>?
    @State private var locationRequest = PostLocationRequest()
    @State private var confirmDiscard = false
    @State private var confirmRetry = false
    @FocusState private var editing: Bool
    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var editorHeight = 200
    #else
    @ScaledMetric(relativeTo: .body) private var editorHeight = 160
    #endif

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    editor
                    submissionStatus
                    PostMediaPickerView(composer: composer)
                    postSettings
                }
                .padding(20)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Nuovo post")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") {
                        if composer.hasDraft { confirmDiscard = true }
                        else { composer.reset(); close() }
                    }.disabled(composer.isBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pubblica") { publish() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!composer.canSubmit || locationRequest.isPending || submitTask != nil)
                }
            }
            .confirmationDialog("Eliminare la bozza?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Elimina bozza", role: .destructive) { composer.reset(); close() }
                Button("Continua a scrivere", role: .cancel) { }
            }
            .confirmationDialog("Pubblicare di nuovo lo stesso testo?", isPresented: $confirmRetry, titleVisibility: .visible) {
                Button("Pubblica di nuovo") { composer.allowAnotherAttempt(); publish() }
            } message: { Text("Se il precedente invio è riuscito, verrà creato un post duplicato.") }
        }
        .interactiveDismissDisabled(composer.hasDraft || composer.isBusy)
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 540)
        #endif
        .onAppear { editing = true }
        .onChange(of: store.instanceMetadata?.instanceUploadLimits, initial: true) { _, limits in
            composer.setUploadLimits(limits)
        }
        .task { await store.loadInstanceMetadata() }
        .onDisappear {
            locationRequest.cancel()
            submitTask?.cancel()
        }
    }

    private var editor: some View {
        TextEditor(text: $composer.content)
            .font(.body)
            .scrollContentBackground(.hidden)
            .focused($editing)
            .overlay(alignment: .topLeading) {
                if composer.content.isEmpty {
                    Text("Che cosa vuoi condividere?")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 5)
                        #if os(iOS)
                        .padding(.top, 8)
                        #endif
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(12)
            .frame(height: editorHeight, alignment: .top)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel("Testo del nuovo post")
            .disabled(composer.isBusy)
    }

    @ViewBuilder
    private var submissionStatus: some View {
        let preflightError = composer.preflightError
        let error = composer.errorMessage
        if preflightError != nil || error != nil || composer.uncertain || composer.isSubmitting {
            VStack(alignment: .leading, spacing: 8) {
                if let preflightError {
                    Label(preflightError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
                if let error, error != preflightError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if composer.uncertain {
                    Button("Chiudi e controlla la timeline", action: checkTimeline)
                    Button("Invia di nuovo") { confirmRetry = true }
                }
                if composer.isSubmitting {
                    ProgressView(composer.attachments.isEmpty ? "Pubblicazione…" : "Caricamento allegati e invio…")
                    Button("Interrompi invio") { submitTask?.cancel() }
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var postSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Impostazioni del post")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Label("Visibilità", systemImage: "eye")
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityHidden(true)
                        Spacer()
                        visibilityPicker
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Visibilità", systemImage: "eye")
                            .accessibilityHidden(true)
                        visibilityPicker
                    }
                }
                Divider()
                locationControl
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var visibilityPicker: some View {
        Picker("Visibilità", selection: $composer.visibility) {
            ForEach(PostVisibility.allCases) { visibility in
                Text(visibility.title).tag(visibility)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .disabled(composer.isBusy)
    }

    private var locationControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { locationRequest.isPending || composer.location != nil }, set: setLocation)) {
                Label("Aggiungi località al post", systemImage: "mappin.and.ellipse")
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .disabled(composer.isBusy || composer.uncertain || composer.publication != nil || submitTask != nil)
            .accessibilityIdentifier("post-location-toggle")
            if locationRequest.isPending {
                ProgressView("Ricerca della posizione…").controlSize(.small)
            }
            Text(locationRequest.message ?? "L’istanza usa le coordinate inviate con il post per trovare una città vicina.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func setLocation(_ enabled: Bool) {
        guard enabled else {
            locationRequest.cancel()
            composer.setLocation(nil)
            return
        }
        editing = false
        let session = store.sessionRevision
        locationRequest.start { coordinates in
            if session == store.sessionRevision { composer.setLocation(coordinates) }
        }
    }

    private func publish() {
        guard submitTask == nil, !locationRequest.isPending, composer.canSubmit else { return }
        editing = false
        let session = store.sessionRevision
        submitTask = Task {
            defer { submitTask = nil }
            if let result = await composer.submit(refreshLimits: { try await store.refreshUploadLimits() }, credentials: { try await store.authorizedCredentials() }) {
                guard store.sessionRevision == session else { return }
                published(result)
            }
        }
    }
}
