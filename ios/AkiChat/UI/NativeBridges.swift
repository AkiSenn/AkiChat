import SwiftUI
import UIKit

struct GrowingTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    func makeUIView(context: Context) -> ComposerTextView {
        let view = ComposerTextView()
        view.font = .systemFont(ofSize: 16)
        view.textColor = .label
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 9, left: 0, bottom: 9, right: 0)
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityLabel = "消息输入框"
        view.accessibilityIdentifier = "message-input"
        view.onHeight = { [weak coordinator = context.coordinator] value in
            guard let coordinator = coordinator, abs(coordinator.parent.height - value) > 0.5 else { return }
            coordinator.parent.height = value
        }
        return view
    }
    func updateUIView(_ view: ComposerTextView, context: Context) {
        context.coordinator.parent = self
        if view.markedTextRange == nil && view.text != text { view.text = text; view.measureHeight() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: GrowingTextView
        init(_ parent: GrowingTextView) { self.parent = parent }
        func textViewDidChange(_ textView: UITextView) { parent.text = textView.text; (textView as? ComposerTextView)?.measureHeight() }
    }
}
final class ComposerTextView: UITextView {
    var onHeight: ((CGFloat) -> Void)?
    private var measuredWidth: CGFloat = 0
    private var revision = 0
    private var saturatedPrefixEnd = 0
    private var sizingWidth: CGFloat = 0
    private var sizingInsets = UIEdgeInsets.zero
    private var sizingPadding: CGFloat = 0
    private var sizingFont: UIFont?
    private weak var observedStorage: NSTextStorage?
    private var storageObserver: NSObjectProtocol?
    private lazy var prefixSizer = UITextView()
    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - measuredWidth) > 0.5 { measureHeight() }
    }
    func measureHeight() {
        guard bounds.width > 1 else { return }
        measuredWidth = bounds.width; revision += 1
        let current = revision
        let height = fittingComposerHeight()
        DispatchQueue.main.async { [weak self] in if self?.revision == current { self?.onHeight?(height) } }
    }
    func fittingComposerHeight() -> CGFloat {
        if saturatedPrefixEnd > 0 {
            if sizingWidth == bounds.width, sizingInsets == textContainerInset,
               sizingPadding == textContainer.lineFragmentPadding, sizingFont == font,
               observedStorage === textStorage { return 140 }
            saturatedPrefixEnd = 0
        }
        let height = min(140, max(42, ceil(sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height)))
        if height == 140 { cacheSaturatedPrefixIfPossible() }
        return height
    }
    private func cacheSaturatedPrefixIfPossible() {
        let storage = textStorage
        guard storage.length > 512 else { return }
        let prefix = (storage.string as NSString).substring(to: 512) as NSString
        let newline = prefix.range(of: "\n", options: .backwards)
        guard newline.location != NSNotFound, newline.location > 0 else { return }
        var end = newline.location
        if prefix.character(at: end - 1) == 13 { end -= 1 } // exclude CRLF, including its extra empty line
        guard end > 0 else { return }
        // A completed paragraph prefix is independent of later edits. Measure
        // without its final newline so the proof excludes the trailing empty line.
        prefixSizer.font = font
        prefixSizer.textContainerInset = textContainerInset
        prefixSizer.textContainer.lineFragmentPadding = textContainer.lineFragmentPadding
        prefixSizer.attributedText = storage.attributedSubstring(from: NSRange(location: 0, length: end))
        guard ceil(prefixSizer.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height) >= 140 else { return }
        if observedStorage !== storage {
            if let token = storageObserver { NotificationCenter.default.removeObserver(token) }
            observedStorage = storage
            storageObserver = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self] note in
                guard let self = self, let changed = note.object as? NSTextStorage else { return }
                if changed.editedRange.location < self.saturatedPrefixEnd { self.saturatedPrefixEnd = 0 }
            }
        }
        saturatedPrefixEnd = NSMaxRange(newline)
        sizingWidth = bounds.width; sizingInsets = textContainerInset
        sizingPadding = textContainer.lineFragmentPadding; sizingFont = font
    }
    deinit { if let token = storageObserver { NotificationCenter.default.removeObserver(token) } }
}
struct ShareFile: Identifiable {
    var id = UUID()
    var url: URL
    enum ChatExport {
        case markdown(Conversation)
        case backup([Conversation])
    }
    private static let writer = DispatchQueue(label: "com.akisenn.akichat.export", qos: .userInitiated)
    static func prepare(_ export: ChatExport, completion: @escaping (Result<ShareFile, Error>) -> Void) {
        writer.async {
            let result = Result { () throws -> ShareFile in
                switch export {
                case .markdown(let conversation):
                    return try make(data: Data(ExportService.markdown(conversation).utf8), ext: "md", label: "Chat")
                case .backup(let conversations):
                    guard conversations.count <= 5000 else { throw AppError.validation("超过 5000 个会话，请按会话分别导出。") }
                    let data = try ExportService.json(conversations)
                    guard data.count <= 80 * 1024 * 1024 else {
                        throw AppError.validation("备份超过 80 MiB 导入上限，请分会话导出或减少附件。")
                    }
                    return try make(data: data, ext: "json", label: "Backup")
                }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    static func make(data: Data, ext: String, label: String = "Presets") throws -> ShareFile {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyyMMdd-HHmmss"
        let name = "AkiChat-\(label)-\(date.string(from: Date()))-\(UUID().uuidString.prefix(8)).\(ext)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return ShareFile(url: url)
    }
}
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    var onFailure: () -> Void = {}
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, error in
            try? FileManager.default.removeItem(at: url)
            if let error = error as NSError?, error.domain != NSCocoaErrorDomain || error.code != NSUserCancelledError {
                DispatchQueue.main.async { onFailure() }
            }
        }
        return controller
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// iOS 14 UITextField with a native keyboard accessory "完成" button for .numberPad dismissal.
struct NumberPadTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var onCommit: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.keyboardType = .numberPad
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.textColor = .label
        field.font = UIFont.preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "完成", style: .done, target: context.coordinator, action: #selector(Coordinator.doneTapped))
        ]
        toolbar.sizeToFit()
        field.inputAccessoryView = toolbar
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text && !uiView.isFirstResponder { uiView.text = text }
        else if uiView.text != text && text.isEmpty { uiView.text = text }
    }
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: NumberPadTextField
        init(_ parent: NumberPadTextField) { self.parent = parent }
        @objc func editingChanged(_ sender: UITextField) { parent.text = sender.text ?? "" }
        @objc func doneTapped() {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            parent.onCommit()
        }
        func textFieldDidEndEditing(_ textField: UITextField) {
            parent.text = textField.text ?? ""
            parent.onCommit()
            textField.text = parent.text
        }
    }
}
