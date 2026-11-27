import Foundation
import ImageIO
import UIKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum ImageService {
    static func validateImported(_ attachment: Attachment) throws {
        guard let source = CGImageSourceCreateWithData(attachment.jpeg as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width == attachment.width, height == attachment.height,
              width > 0, height > 0, width <= 2048, height <= 2048 else {
            throw AppError.validation("导入记录含有无效图片，或图片尺寸与元数据不一致。")
        }
    }
    static func prepare(url: URL, dimension: Int = 2048, quality preferredQuality: Double = 0.82) throws -> Attachment {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw AppError.validation("无法读取图片，请选择其他图片重试。") }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: min(2048, max(512, dimension)),
            kCGImageSourceShouldCacheImmediately: true]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw AppError.validation("图片解码失败，请重新选择。") }
        let image = UIImage(cgImage: cgImage)
        for quality in [min(0.95, max(0.4, preferredQuality)), 0.45, 0.3] {
            if let data = image.jpegData(compressionQuality: quality), data.count <= 4 * 1024 * 1024 {
                return Attachment(jpeg: data, width: cgImage.width, height: cgImage.height)
            }
        }
        throw AppError.validation("压缩后的图片仍超过 4 MiB，请选择较小图片重试。")
    }
}

struct PhotoPicker: UIViewControllerRepresentable {
    @Environment(\.presentationMode) var presentation
    let completion: (Result<Attachment, Error>) -> Void
    var dimension = 2048
    var quality = 0.82
    var selectionLimit = 4
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images; configuration.selectionLimit = min(4, max(1, selectionLimit))
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: PhotoPicker
        init(_ parent: PhotoPicker) { self.parent = parent }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.presentation.wrappedValue.dismiss()
            guard !results.isEmpty else { return }
            let group = DispatchGroup()
            let lock = NSLock()
            var ordered = Array<Result<Attachment, Error>?>(repeating: nil, count: results.count)
            for (index, result) in results.enumerated() {
                let provider = result.itemProvider
                guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
                    lock.lock(); ordered[index] = .failure(AppError.validation("所选文件不是图片")); lock.unlock()
                    continue
                }
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [parent] url, error in
                    let loaded: Result<Attachment, Error>
                    if let url = url { loaded = Result { try ImageService.prepare(url: url, dimension: parent.dimension, quality: parent.quality) } }
                    else { loaded = .failure(error ?? AppError.validation("相册图片下载失败，请重新选择以重试。")) }
                    lock.lock(); ordered[index] = loaded; lock.unlock()
                    group.leave()
                }
            }
            group.notify(queue: .main) { [parent] in
                for item in ordered.compactMap({ $0 }) { parent.completion(item) }
            }
        }
    }
}
