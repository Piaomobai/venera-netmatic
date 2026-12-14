import UIKit
import Flutter

class DirectoryPicker: NSObject, UIDocumentPickerDelegate {
    private var result: FlutterResult?
    /// The picked folder stays accessible while the app runs: it may become
    /// the storage path, which is used until the app quits.
    private static var accessedURLs: [URL] = []

    // 初始化选择目录方法
    func selectDirectory(result: @escaping FlutterResult) {
        self.result = result

        // 配置 UIDocumentPicker 为目录选择模式
        let documentPicker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        documentPicker.delegate = self
        documentPicker.allowsMultipleSelection = false

        // keyWindow is nil on multi-scene iPads and during transitions; never
        // leave the Dart call waiting without an answer.
        guard let rootViewController = DirectoryPicker.presentingController() else {
            finish(nil)
            return
        }
        rootViewController.present(documentPicker, animated: true, completion: nil)
    }

    static func presentingController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
            ?? UIApplication.shared.delegate?.window ?? nil
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }

    private func finish(_ value: Any?) {
        result?(value)
        result = nil
    }

    // 处理选择完成后的结果
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else {
            finish(nil)
            return
        }
        // Folders outside the app container are unreadable without this.
        if url.startAccessingSecurityScopedResource() {
            DirectoryPicker.accessedURLs.append(url)
        }
        finish(url.path)
    }

    // 处理取消选择情况
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(nil)
    }
}

/// Keeps a user-chosen storage folder readable across launches with a
/// bookmark, as the macOS runner does.
enum StorageBookmark {
    static func register(with messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: "venera/storage_bookmark", binaryMessenger: messenger)
        channel.setMethodCallHandler { call, result in
            switch call.method {
            case "create":
                guard let path = call.arguments as? String else {
                    result(FlutterError(code: "INVALID_ARGUMENTS", message: "Missing path", details: nil))
                    return
                }
                do {
                    let data = try URL(fileURLWithPath: path, isDirectory: true).bookmarkData(
                        options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                    result(FlutterStandardTypedData(bytes: data))
                } catch {
                    result(FlutterError(code: "bookmark_failed", message: error.localizedDescription, details: nil))
                }
            case "resolve":
                guard let bookmark = call.arguments as? FlutterStandardTypedData else {
                    result(FlutterError(code: "INVALID_ARGUMENTS", message: "Missing bookmark", details: nil))
                    return
                }
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: bookmark.data, options: [],
                                         relativeTo: nil, bookmarkDataIsStale: &stale) else {
                    result(nil)
                    return
                }
                // Folders inside the app container need no scoped access.
                _ = url.startAccessingSecurityScopedResource()
                var refreshed: Any = NSNull()
                if stale, let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil,
                                                           relativeTo: nil) {
                    refreshed = FlutterStandardTypedData(bytes: data)
                }
                result(["path": url.path, "bookmark": refreshed])
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }
}
