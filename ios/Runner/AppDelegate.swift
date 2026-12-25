import Flutter
import UIKit
import UniformTypeIdentifiers
import Foundation // 添加此行

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  var flutterResult: FlutterResult?
  var directoryPath: URL!

  // 定义插件通道名称
  private var directoryPicker: DirectoryPicker?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    StartupLog.write("native: launched, iOS \(UIDevice.current.systemVersion)", reset: true)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // With the UIScene life cycle (required by the iOS 27 SDK) the window does
  // not exist yet in didFinishLaunchingWithOptions, so plugins and channels
  // are registered once the storyboard has created the Flutter engine.
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    StartupLog.write("native: Flutter engine created")
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    StartupLog.write("native: plugins registered")

    let messenger = engineBridge.applicationRegistrar.messenger()

    StorageBookmark.register(with: messenger)

    let methodChannel = FlutterMethodChannel(name: "venera/method_channel", binaryMessenger: messenger)
    methodChannel.setMethodCallHandler { (call, result) in
      if call.method == "getProxy" {
        if let proxySettings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as NSDictionary?,
          (proxySettings.object(forKey: kCFNetworkProxiesHTTPEnable) as? Int ?? 0) != 0,
          let host = proxySettings.object(forKey: kCFNetworkProxiesHTTPProxy) as? String,
          let port = proxySettings.object(forKey: kCFNetworkProxiesHTTPPort) as? Int {
          let proxyConfig = "\(host):\(port)"
          result(proxyConfig)
        } else {
          result("")
        }
      } else if call.method == "setScreenOn" {
        if let arguments = call.arguments as? Bool {
          let screenOn = arguments
          UIApplication.shared.isIdleTimerDisabled = screenOn
        }
        result(nil)
      } else if call.method == "getDirectoryPath" {
        self.flutterResult = result
        self.getDirectoryPath()
      } else if call.method == "stopAccessingSecurityScopedResource" {
        self.directoryPath?.stopAccessingSecurityScopedResource()
        self.directoryPath = nil
        result(nil)
      } else if call.method == "selectDirectory" {
        self.directoryPicker = DirectoryPicker()
        self.directoryPicker?.selectDirectory(result: result)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func getDirectoryPath() {
    let documentPicker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.folder], asCopy: false)
    documentPicker.delegate = self
    documentPicker.allowsMultipleSelection = false
    documentPicker.directoryURL = nil
    documentPicker.modalPresentationStyle = .formSheet

    // The app delegate's window is nil under the UIScene life cycle.
    if let rootViewController = DirectoryPicker.presentingController() {
      rootViewController.present(documentPicker, animated: true, completion: nil)
    } else {
      flutterResult?(nil)
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    self.directoryPath = urls.first
    if self.directoryPath == nil {
      flutterResult?(nil)
      return
    }

    let success = self.directoryPath.startAccessingSecurityScopedResource()

    if success {
      flutterResult?(self.directoryPath.path)
    } else {
      flutterResult?(nil)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    flutterResult?(nil)
  }
}

/// The native half of lib/utils/startup_trace.dart. If the screen stays blank,
/// this file in the app's Documents folder tells how far the launch got.
enum StartupLog {
  static func write(_ line: String, reset: Bool = false) {
    guard let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return }
    let url = folder.appendingPathComponent("venera-startup.log")
    let previous = reset ? "" : (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    try? (previous + line + "\n").write(to: url, atomically: true, encoding: .utf8)
  }
}
