import Flutter
import PhotosUI
import StoreKit
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SealPicker") {
      SealPicker.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ReviewAsk") {
      ReviewAsk.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BackupFiles") {
      BackupFiles.register(with: registrar)
    }
  }
}

/// Apple's rating dialog after the third PDF share, once per app version.
enum ReviewAsk {
  private static let sharesKey = "mitsumori.review.pdfShares"
  private static let versionKey = "mitsumori.review.askedVersion"
  private static let sharesBeforeAsking = 3

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "jp.mitsumori.app/review_ask",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      if call.method == "pdfShared" {
        pdfShared()
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func pdfShared() {
    let defaults = UserDefaults.standard
    let shares = defaults.integer(forKey: sharesKey) + 1
    defaults.set(shares, forKey: sharesKey)
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    guard shares >= sharesBeforeAsking, defaults.string(forKey: versionKey) != version else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) else { return }
      defaults.set(version, forKey: versionKey)
      SKStoreReviewController.requestReview(in: scene)
    }
  }
}

/// 印影 / ロゴ picker. PHPickerViewController shows the photo library out of
/// process, so the app never asks for photo library access and Info.plist
/// needs no NSPhotoLibraryUsageDescription.
final class SealPicker: NSObject, FlutterPlugin, PHPickerViewControllerDelegate {
  private var pending: FlutterResult?
  private var photoMode = false

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "jp.mitsumori.app/seal_picker",
      binaryMessenger: registrar.messenger()
    )
    let instance = SealPicker()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "pick" || call.method == "pickPhotos" else {
      result(FlutterMethodNotImplemented)
      return
    }
    if pending != nil {
      result(FlutterError(code: "busy", message: "picker already open", details: nil))
      return
    }
    guard let presenter = SealPicker.topViewController() else {
      result(FlutterError(code: "no_view", message: "no view controller", details: nil))
      return
    }
    var config = PHPickerConfiguration()
    config.filter = .images
    photoMode = call.method == "pickPhotos"
    if photoMode {
      let args = call.arguments as? [String: Any]
      config.selectionLimit = max(1, (args?["limit"] as? Int) ?? 1)
    } else {
      config.selectionLimit = 1
    }
    let picker = PHPickerViewController(configuration: config)
    picker.delegate = self
    pending = result
    presenter.present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    if photoMode {
      finishPhotos(results)
      return
    }
    guard let provider = results.first?.itemProvider,
      provider.canLoadObject(ofClass: UIImage.self)
    else {
      finish(nil)
      return
    }
    provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
      let png = (object as? UIImage).flatMap { SealPicker.downscaledPNG($0, maxSide: 600) }
      DispatchQueue.main.async { self?.finish(png) }
    }
  }

  /// 現場写真: JPEG, long side up to 1600 px, in the order picked.
  private func finishPhotos(_ results: [PHPickerResult]) {
    var images = [Data?](repeating: nil, count: results.count)
    let group = DispatchGroup()
    for (index, item) in results.enumerated() {
      let provider = item.itemProvider
      guard provider.canLoadObject(ofClass: UIImage.self) else { continue }
      group.enter()
      provider.loadObject(ofClass: UIImage.self) { object, _ in
        let jpeg = (object as? UIImage).flatMap { SealPicker.downscaledJPEG($0, maxSide: 1600) }
        DispatchQueue.main.async {
          images[index] = jpeg
          group.leave()
        }
      }
    }
    group.notify(queue: .main) { [weak self] in
      let result = self?.pending
      self?.pending = nil
      result?(images.compactMap { $0 }.map { FlutterStandardTypedData(bytes: $0) })
    }
  }

  private static func downscaledJPEG(_ image: UIImage, maxSide: CGFloat) -> Data? {
    let size = image.size
    guard size.width > 0, size.height > 0 else { return nil }
    let scale = min(1, maxSide / max(size.width, size.height))
    let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(size: target, format: format)
    let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    return resized.jpegData(compressionQuality: 0.75)
  }

  private func finish(_ png: Data?) {
    let result = pending
    pending = nil
    if let png = png {
      result?(FlutterStandardTypedData(bytes: png))
    } else {
      result?(nil)
    }
  }

  private static func downscaledPNG(_ image: UIImage, maxSide: CGFloat) -> Data? {
    let size = image.size
    guard size.width > 0, size.height > 0 else { return nil }
    let scale = min(1, maxSide / max(size.width, size.height))
    let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1
    format.opaque = false
    let renderer = UIGraphicsImageRenderer(size: target, format: format)
    let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    return resized.pngData()
  }

  static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
      ?? scenes.flatMap { $0.windows }.first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }
}

/// Saves a backup file to, or opens one from, iCloud Drive (or any Files
/// location) with the system document picker. No iCloud entitlement needed.
final class BackupFiles: NSObject, FlutterPlugin, UIDocumentPickerDelegate {
  private var pending: FlutterResult?
  private var opening = false

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "jp.mitsumori.app/backup_files",
      binaryMessenger: registrar.messenger()
    )
    let instance = BackupFiles()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if pending != nil {
      result(FlutterError(code: "busy", message: "picker already open", details: nil))
      return
    }
    guard let presenter = SealPicker.topViewController() else {
      result(FlutterError(code: "no_view", message: "no view controller", details: nil))
      return
    }
    let picker: UIDocumentPickerViewController
    switch call.method {
    case "save":
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        result(FlutterError(code: "bad_args", message: "path missing", details: nil))
        return
      }
      picker = UIDocumentPickerViewController(forExporting: [URL(fileURLWithPath: path)], asCopy: true)
      opening = false
    case "open":
      picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .data], asCopy: true)
      picker.allowsMultipleSelection = false
      opening = true
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    picker.delegate = self
    pending = result
    presenter.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let result = pending
    pending = nil
    if opening {
      guard let url = urls.first, let data = try? Data(contentsOf: url),
        let text = String(data: data, encoding: .utf8)
      else {
        result?(FlutterError(code: "read_failed", message: "could not read file", details: nil))
        return
      }
      result?(text)
    } else {
      result?(true)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let result = pending
    pending = nil
    result?(opening ? nil : false)
  }
}
