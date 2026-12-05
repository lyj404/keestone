import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // AutoType global shortcut and CGEvent typing.
    AutoTypeChannel.register(with: flutterViewController.engine.binaryMessenger, picker: self)

    super.awakeFromNib()
  }
}
