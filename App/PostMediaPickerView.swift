import SwiftUI
#if os(iOS)
import PhotosUI
import CoreTransferable
#endif
import UniformTypeIdentifiers
import ImageIO
import AVKit
import OpenBookCore

#if os(iOS)
private struct PickedPostMedia: Transferable, Sendable {
    let file: DraftMediaFile
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in try receive(received.file) }
        FileRepresentation(importedContentType: .movie) { received in try receive(received.file) }
    }
    nonisolated private static func receive(_ url: URL) throws -> Self {
        let imageType = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
        guard let type = imageType ?? UTType(filenameExtension: url.pathExtension),
              type.conforms(to: .image) || type.conforms(to: .movie), let mime = type.preferredMIMEType else {
            throw OpenBookError.message("Non è possibile riconoscere il formato della foto o del video.")
        }
        return Self(file: try DraftMediaFile(copying: url, mimeType: mime))
    }
}
#endif

struct PostMediaPickerView: View {
    @EnvironmentObject private var store: AppStore
    @Bindable var composer: PostComposer
    #if os(iOS)
    @State private var selection: [PhotosPickerItem] = []
    #endif
    @State private var isPickingFiles = false
    @State private var importError: String?
    @State private var importTask: Task<Void, Never>?
    @State private var preview: DraftMediaFile?

    private var remaining: Int { max(0, (composer.uploadLimits?.maxAttachmentsPerPost ?? 0) - composer.attachments.count) }
    private var canAdd: Bool {
        !composer.isBusy && !composer.uncertain && composer.publication == nil && remaining > 0
    }

    private var fileTypes: [UTType] {
        guard let limits = composer.uploadLimits else { return [] }
        var types: [UTType] = limits.allowsAudio ? [.audio] : []
        #if os(macOS)
        if limits.allowsImages { types.append(.image) }
        if limits.allowsVideo { types.append(contentsOf: [.movie, .video]) }
        #endif
        return types
    }

    #if os(iOS)
    private var filter: PHPickerFilter {
        guard let limits = composer.uploadLimits else { return .images }
        if !limits.allowsVideo { return .images }
        if !limits.allowsImages { return .videos }
        return .any(of: [.images, .videos])
    }
    private var pickerTitle: String {
        guard let limits = composer.uploadLimits else { return "Foto o video" }
        return limits.allowsVideo ? (limits.allowsImages ? "Foto o video" : "Video") : "Foto"
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Allegati")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let limits = composer.uploadLimits, limits.allowsMedia {
                    Text("\(composer.attachments.count) di \(limits.maxAttachmentsPerPost)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("\(composer.attachments.count) allegati su un massimo di \(limits.maxAttachmentsPerPost)")
                }
            }
            if let limits = composer.uploadLimits, limits.allowsMedia {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { pickerButtons }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { pickerButtons }
                }
                .buttonStyle(.bordered)
                #if os(iOS)
                .controlSize(.large)
                #endif
                .disabled(!canAdd)
            } else if store.instanceMetadataError != nil {
                Text("Impossibile verificare i limiti degli allegati.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Riprova", action: reloadLimits)
                    .font(.footnote).disabled(composer.isBusy)
            } else if store.instanceMetadata == nil {
                ProgressView("Verifica disponibilità allegati…")
                    .controlSize(.small).font(.footnote)
            } else {
                Text("Gli allegati non sono disponibili su questa istanza.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Aggiorna disponibilità", action: reloadLimits)
                    .font(.footnote).disabled(composer.isBusy)
            }
            if composer.isImporting {
                HStack {
                    ProgressView("Preparazione allegati…")
                    Button("Interrompi") { importTask?.cancel() }
                }
            }
            if let importError, importError != composer.errorMessage {
                Label(importError, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.red)
            }
            ForEach(Array(composer.attachments.enumerated()), id: \.element.id) { index, attachment in
                attachmentRow(attachment, at: index)
            }
            if let limits = composer.uploadLimits, limits.allowsMedia {
                DisclosureGroup("Limiti di caricamento") {
                    uploadDetails(limits)
                        .padding(.top, 6)
                }
                .font(.footnote)
            }
        }
        .fileImporter(isPresented: $isPickingFiles, allowedContentTypes: fileTypes, allowsMultipleSelection: true,
                      onCompletion: importFiles)
        #if os(iOS)
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            selection = []
            importItems(items) { item, _, _ in
                guard let picked = try await item.loadTransferable(type: PickedPostMedia.self) else {
                    throw OpenBookError.message("Impossibile importare un allegato dalla libreria.")
                }
                return picked.file
            }
        }
        #endif
        .onDisappear { importTask?.cancel() }
        .sheet(item: $preview) { DraftMediaPreview(file: $0) }
    }

    @ViewBuilder
    private var pickerButtons: some View {
        #if os(iOS)
        let title = pickerTitle
        PhotosPicker(selection: $selection, maxSelectionCount: max(1, remaining), selectionBehavior: .ordered,
                     matching: filter, preferredItemEncoding: .compatible) {
            Label(title, systemImage: "photo.on.rectangle")
        }
        #endif
        if !fileTypes.isEmpty {
            Button {
                isPickingFiles = true
            } label: {
                #if os(iOS)
                Label("Audio da File", systemImage: "waveform")
                #else
                Label("Allega file", systemImage: "paperclip")
                #endif
            }
        }
    }

    private func uploadDetails(_ limits: InstanceUploadLimits) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if limits.allowsImages {
                Text("Foto e audio fino a \(InstanceUploadLimits.describe(limits.maxAttachmentBytes)) per file.")
            }
            if limits.allowsVideo, let videoBytes = limits.maxVideoAttachmentBytes {
                Text("Video fino a \(InstanceUploadLimits.describe(videoBytes)) per file. L’istanza li elabora prima della pubblicazione.")
            } else {
                Text("Questa istanza non supporta i video.")
            }
            if let bytes = composer.requestByteCount, let maximum = limits.maxRequestBytes {
                Text("Dimensione totale dell’invio: \(InstanceUploadLimits.describe(bytes)) di \(InstanceUploadLimits.describe(maximum)).")
            } else if let maximum = limits.maxRequestBytes {
                Text("Dimensione totale dell’invio fino a \(InstanceUploadLimits.describe(maximum)), inclusi testo e allegati.")
            } else if let bytes = composer.requestByteCount {
                Text("Dimensione totale dell’invio: \(InstanceUploadLimits.describe(bytes)).")
            }
            if store.instanceMetadataError != nil {
                Text("Impossibile aggiornare i limiti. Sono mostrati gli ultimi valori disponibili.")
            }
            Button("Aggiorna limiti", action: reloadLimits)
                .disabled(composer.isBusy)
        }
        .foregroundStyle(.secondary)
    }

    private func attachmentRow(_ attachment: DraftAttachment, at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { preview = attachment.file } label: {
                    DraftMediaThumbnail(file: attachment.file)
                        .frame(width: 48, height: 48)
                        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Anteprima allegato \(index + 1)")
                VStack(alignment: .leading, spacing: 3) {
                    Text(attachment.file.mediaTitle).font(.subheadline.weight(.semibold))
                    Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.file.byteCount), countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("Sposta prima", systemImage: "arrow.up") {
                        composer.moveAttachment(id: attachment.id, offset: -1)
                    }
                    .disabled(index == 0)
                    Button("Sposta dopo", systemImage: "arrow.down") {
                        composer.moveAttachment(id: attachment.id, offset: 1)
                    }
                    .disabled(index == composer.attachments.count - 1)
                    Divider()
                    Button("Rimuovi allegato", systemImage: "trash", role: .destructive) {
                        composer.removeAttachment(id: attachment.id)
                        importError = nil
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .imageScale(.large)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Azioni per l’allegato \(index + 1)")
            }
            TextField("Descrizione alternativa (facoltativa)", text: Binding(
                get: { composer.attachments.first { $0.id == attachment.id }?.altText ?? "" },
                set: { composer.setAltText(id: attachment.id, text: $0) }), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Descrizione alternativa allegato \(index + 1)")
            if attachment.altText.unicodeScalars.count > 1000 {
                Text("La descrizione può contenere al massimo 1000 caratteri.")
                    .font(.caption).foregroundStyle(.red)
            }
        }
        .padding(12)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .disabled(composer.isBusy || composer.uncertain)
    }

    private func reloadLimits() {
        Task { await store.loadInstanceMetadata() }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            let types = fileTypes
            importItems(urls) { url, limits, position in
                try await SelectedMediaFile.copy(url, types: types, limits: limits, position: position)
            }
        case .failure(let error):
            importError = error.localizedDescription
        }
    }

    private func importItems<Item: Sendable>(_ items: [Item],
                                             load: @escaping @MainActor (Item, InstanceUploadLimits, Int) async throws -> DraftMediaFile) {
        guard !items.isEmpty, canAdd else { return }
        composer.isImporting = true
        importError = nil
        importTask = Task {
            defer { composer.isImporting = false; importTask = nil }
            for item in items {
                do {
                    try Task.checkCancellation()
                    guard let limits = composer.uploadLimits, remaining > 0 else {
                        importError = "È stato raggiunto il numero massimo di allegati consentito dall’istanza."
                        break
                    }
                    let file = try await load(item, limits, composer.attachments.count + 1)
                    try Task.checkCancellation()
                    if !composer.add(DraftAttachment(file: file)) { importError = composer.errorMessage }
                } catch {
                    if Task.isCancelled { break }
                    importError = error.localizedDescription
                }
            }
        }
    }
}

private final class SelectedMediaFile: @unchecked Sendable {
    // Coordination runs on one worker. Foundation permits cancel() from another thread.
    private let coordinator = NSFileCoordinator()

    static func copy(_ url: URL, types: [UTType], limits: InstanceUploadLimits, position: Int) async throws -> DraftMediaFile {
        let selection = SelectedMediaFile()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            var coordinationError: NSError?
            var result: Result<DraftMediaFile, Error>?
            try Task.checkCancellation()
            selection.coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { file in
                result = Result {
                    try Task.checkCancellation()
                    let info = try file.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey, .fileSizeKey])
                    guard info.isRegularFile == true, let size = info.fileSize, size > 0 else {
                        throw OpenBookError.message("Il file selezionato è vuoto o non disponibile.")
                    }
                    let candidates = [info.contentType, UTType(filenameExtension: file.pathExtension)].compactMap { $0 }
                    guard let type = candidates.first(where: { candidate in types.contains(where: candidate.conforms(to:)) }),
                          let mime = type.preferredMIMEType else {
                        throw OpenBookError.message("Il formato del file selezionato non è supportato.")
                    }
                    try limits.validateFile(mimeType: mime, byteCount: Int64(size), position: position)
                    return try DraftMediaFile(copying: file, mimeType: mime)
                }
            }
            try Task.checkCancellation()
            if let coordinationError { throw coordinationError }
            guard let result else { throw OpenBookError.message("Impossibile leggere il file selezionato.") }
            return try result.get()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
            selection.coordinator.cancel()
        }
    }
}

private extension DraftMediaFile {
    var mediaTitle: String {
        if mimeType.hasPrefix("video/") { return "Video" }
        if mimeType.hasPrefix("audio/") { return "Audio" }
        return "Foto"
    }

    var mediaIcon: String {
        if mimeType.hasPrefix("video/") { return "play.rectangle.fill" }
        if mimeType.hasPrefix("audio/") { return "waveform" }
        return "photo"
    }
}

private struct DraftMediaThumbnail: View {
    let file: DraftMediaFile
    var maxPixels = 160
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else { Image(systemName: file.mediaIcon).font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true) }
        }.task(id: file.id) {
            if file.mimeType.hasPrefix("image/"), let source = CGImageSourceCreateWithURL(file.url as CFURL, nil) {
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixels
                ] as CFDictionary)
            }
        }
    }
}

private struct DraftMediaPreview: View {
    let file: DraftMediaFile
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer
    init(file: DraftMediaFile) {
        self.file = file
        _player = State(initialValue: file.mimeType.hasPrefix("image/") ? AVPlayer() : AVPlayer(url: file.url))
    }
    var body: some View {
        NavigationStack {
            Group {
                if file.mimeType.hasPrefix("image/") { DraftMediaThumbnail(file: file, maxPixels: 2048) }
                else { VideoPlayer(player: player) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("Anteprima allegato")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Chiudi") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
        .onDisappear { player.pause() }
    }
}
