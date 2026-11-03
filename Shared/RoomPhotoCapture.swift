import SwiftUI
import UIKit

struct RoomPhotoCapture:UIViewControllerRepresentable {
    let completion:(UIImage?)->Void
    func makeCoordinator()->Coordinator { Coordinator(completion:completion) }
    func makeUIViewController(context:Context)->UIImagePickerController {
        let picker=UIImagePickerController();picker.sourceType = .camera;picker.delegate=context.coordinator
        return picker
    }
    func updateUIViewController(_ controller:UIImagePickerController,context:Context) { }
    final class Coordinator:NSObject,UIImagePickerControllerDelegate,UINavigationControllerDelegate {
        let completion:(UIImage?)->Void
        init(completion:@escaping (UIImage?)->Void) { self.completion=completion }
        func imagePickerControllerDidCancel(_ picker:UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker:UIImagePickerController,didFinishPickingMediaWithInfo info:[UIImagePickerController.InfoKey:Any]) { completion(info[.originalImage] as? UIImage) }
    }
}
