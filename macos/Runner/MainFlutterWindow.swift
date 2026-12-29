import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    self.title = "Garmin Training Transfer"
    self.minSize = NSSize(width: 1000, height: 640)
    self.setFrame(NSRect(x: 0, y: 0, width: 1180, height: 820), display: true)
    self.center()

    super.awakeFromNib()
  }
}
