import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    FlutterMethodChannel(name: "semf/device", binaryMessenger: flutterViewController.engine.binaryMessenger).setMethodCallHandler { call, result in
      switch call.method {
      case "args":
        result(Array(ProcessInfo.processInfo.arguments.dropFirst().filter { !$0.hasPrefix("-") }))
      case "dir":
        result("/tmp/sem4")
      case "keepAwake":
        result(nil)
      case "state":
        result([
          "thermal": ["nominal", "fair", "serious", "critical"][ProcessInfo.processInfo.thermalState.rawValue],
          "physicalMemoryMb": ProcessInfo.processInfo.physicalMemory >> 20,
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
