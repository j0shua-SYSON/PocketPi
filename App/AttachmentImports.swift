import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import VisionKit

@MainActor @Observable final class AttachmentImports {
    struct Item: Identifiable {
        let id: UUID
        let composer: UUID
        let name: String
        var error: String?
        var progress: Progress?
    }
    private(set) var items: [Item] = []
    func remove(_ id: UUID) {
        items.first { $0.id == id }?.progress?.cancel()
        items.removeAll { $0.id == id }
    }
    func add(_ provider: NSItemProvider, composer: UUID, folders: [MountedFolder], drafts: DraftStore) {
        let id = UUID()
        items.append(Item(id: id, composer: composer, name: provider.suggestedName ?? "Attachment"))
        let isImage = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        let progress = FilesImport.load(provider, type: isImage ? .image : .item) { result in
            Task { @MainActor in
                guard self.items.contains(where: { $0.id == id }) else { return }
                switch result {
                case .success(let document): self.prepare(document, id: id, composer: composer, folders: folders, drafts: drafts)
                case .failure(let error): self.fail(id, error)
                }
            }
        }
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].progress = progress }
    }
    func add(_ document: PickedDocument, composer: UUID, folders: [MountedFolder], drafts: DraftStore) {
        let id = UUID()
        items.append(Item(id: id, composer: composer, name: document.url.lastPathComponent))
        prepare(document, id: id, composer: composer, folders: folders, drafts: drafts)
    }
    private func prepare(_ document: PickedDocument, id: UUID, composer: UUID, folders: [MountedFolder], drafts: DraftStore) {
        Task {
            do {
                let attachment = try await Task.detached(priority: .userInitiated) {
                    try ComposerInputs.prepare(document, folders: folders, id: id)
                }.value
                guard items.contains(where: { $0.id == id }) else { attachment.discard(); return }
                drafts[composer].attachments.append(attachment)
                remove(id)
            } catch { fail(id, error) }
        }
    }
    private func fail(_ id: UUID, _ error: Error) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].error = error.localizedDescription
    }
}

struct DraftAttachmentChip: View {
    let item: DraftAttachment
    let preview: URL?
    let remove: () -> Void
    @State private var previewURL: URL?
    @State private var thumbnail: UIImage?
    var body: some View {
        HStack(spacing:PocketSpacing.tight) {
            Button {
                previewURL = preview
            } label: {
                HStack(spacing:PocketSpacing.small) {
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFill().frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius:PocketCorner.thumbnail,style:.continuous)).accessibilityHidden(true)
                    } else { Image(systemName: item.isPhoto ? "photo" : "doc") }
                    Text(item.name).adaptiveLines(1).truncationMode(.middle)
                }.padding(.leading, 9).frame(minHeight: 44)
            }.disabled(preview == nil).accessibilityLabel(item.isPhoto ? "Attached photo, " + item.name : item.name)
            Button(action: remove) { Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel(item.isPhoto ? "Remove photo" : "Remove " + item.name)
                .accessibilityIdentifier(item.isPhoto ? "remove-photo" : "remove-file")
        }
        .font(.subheadline).buttonStyle(.plain).background(.quaternary, in: RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous))
        .quickLookPreview($previewURL)
        .contextMenu { Button("Remove", systemImage: "minus.circle", role: .destructive, action: remove) }
        .task(id: item.id) {
            guard item.isPhoto else { return }
            let url = item.photoURL
            thumbnail = await Task.detached { ChatPhoto.thumbnail(at: url) }.value
        }
    }
}

struct CameraInput: UIViewControllerRepresentable {
    let picked: ([NSItemProvider]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(picked: picked) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ view: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let picked: ([NSItemProvider]) -> Void
        init(picked: @escaping ([NSItemProvider]) -> Void) { self.picked = picked }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picked([]) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            picked((info[.originalImage] as? UIImage).map { [NSItemProvider(object: $0)] } ?? [])
        }
    }
}

struct DocumentScanner: UIViewControllerRepresentable {
    let picked: ([NSItemProvider]) -> Void
    let failed: (Error) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }
    func updateUIViewController(_ view: VNDocumentCameraViewController, context: Context) {}
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let owner: DocumentScanner
        init(_ owner: DocumentScanner) { self.owner = owner }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { owner.picked([]) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { owner.failed(error) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            owner.picked((0..<scan.pageCount).map { page in
                let provider = NSItemProvider(object: scan.imageOfPage(at: page))
                provider.suggestedName = "Scan \(page + 1).jpg"
                return provider
            })
        }
    }
}
