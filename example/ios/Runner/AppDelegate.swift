import Flutter
import UIKit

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
    let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "semf")!.messenger()
    FlutterMethodChannel(name: "semf/device", binaryMessenger: messenger).setMethodCallHandler { call, result in
      switch call.method {
      case "args":
        result(Array(ProcessInfo.processInfo.arguments.dropFirst()))
      case "dir":
        result(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path)
      case "keepAwake":
        UIApplication.shared.isIdleTimerDisabled = (call.arguments as? Bool) ?? false
        result(nil)
      case "state":
        UIDevice.current.isBatteryMonitoringEnabled = true
        let thermal = ["nominal", "fair", "serious", "critical"][ProcessInfo.processInfo.thermalState.rawValue]
        result([
          "battery": UIDevice.current.batteryLevel,
          "charging": UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full,
          "thermal": thermal,
          "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
          "physicalMemoryMb": ProcessInfo.processInfo.physicalMemory >> 20,
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
