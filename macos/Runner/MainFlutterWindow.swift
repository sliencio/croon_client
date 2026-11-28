import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    FlutterMethodChannel(
      name: "croon/desktop_window",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    ).setMethodCallHandler { [weak self] call, result in
      guard call.method == "compactSurface", let argb = call.arguments as? NSNumber else {
        result(FlutterMethodNotImplemented)
        return
      }
      let value = argb.uint32Value
      self?.backgroundColor = NSColor(
        srgbRed: CGFloat((value >> 16) & 0xff) / 255,
        green: CGFloat((value >> 8) & 0xff) / 255,
        blue: CGFloat(value & 0xff) / 255,
        alpha: 1
      )
      // window_manager makes a hidden-title window translucent by default.
      self?.isOpaque = true
      self?.contentView?.needsLayout = true
      self?.contentView?.layoutSubtreeIfNeeded()
      result(nil)
    }

    super.awakeFromNib()
  }
}
