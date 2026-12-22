import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let registrar = registrar(forPlugin: "PosStorageMonitor") {
      FlutterMethodChannel(name: "restaurant_pos/storage", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in
          guard call.method == "availableBytes", let path = call.arguments as? String else {
            result(FlutterMethodNotImplemented)
            return
          }
          DispatchQueue.global(qos: .utility).async {
            let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path)
            let available = (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
            DispatchQueue.main.async { result(available) }
          }
        }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
