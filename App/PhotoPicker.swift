import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PhotoPicker: UIViewControllerRepresentable {
    let picked:([NSItemProvider]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(picked:picked) }
    func makeUIViewController(context:Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary:.shared())
        config.filter = .images
        config.selectionLimit = 0
        config.selection = .ordered
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration:config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker:PHPickerViewController,context:Context) {}
    final class Coordinator:NSObject, PHPickerViewControllerDelegate {
        let picked:([NSItemProvider]) -> Void
        init(picked:@escaping ([NSItemProvider]) -> Void) { self.picked = picked }
        func picker(_ picker:PHPickerViewController,didFinishPicking results:[PHPickerResult]) { picked(results.map(\.itemProvider)) }
    }
}
