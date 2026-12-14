import Cocoa
import Darwin
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var browserIntegrationChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let channel = FlutterMethodChannel(
      name: "keestone/browser_integration",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "prepareEndpoint" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let path = Self.prepareBrowserEndpoint() else {
        result(FlutterError(code: "endpoint_unavailable", message: nil, details: nil))
        return
      }
      result(path)
    }
    browserIntegrationChannel = channel

    super.awakeFromNib()
  }

  private static func prepareBrowserEndpoint() -> String? {
    let uid = getuid()
    // NSHomeDirectory() can point inside the app sandbox.
    guard let user = getpwuid(uid) else { return nil }
    let directory = String(cString: user.pointee.pw_dir) + "/.keestone-browser"
    if mkdir(directory, 0o700) != 0 && errno != EEXIST { return nil }
    var info = stat()
    guard lstat(directory, &info) == 0,
      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
      info.st_mode & 0o777 == 0o700,
      info.st_uid == uid
    else { return nil }
    return directory + "/endpoint-v1"
  }
}
