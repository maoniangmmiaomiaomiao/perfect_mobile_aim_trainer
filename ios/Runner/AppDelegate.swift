import CoreMotion
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private let gyro = GyroStreamHandler()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let registrar = self.registrar(forPlugin: "AimRankedGyro") {
      FlutterEventChannel(name: "aimranked/gyro", binaryMessenger: registrar.messenger())
        .setStreamHandler(gyro)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

/// Streams gyro aim input as [dYaw, dPitch, dt]: radians turned in *screen*
/// space since the previous event, and the seconds that covered.
///
/// Uses CoreMotion's device-motion rotation rate, which is sensor-fused and
/// bias-corrected (the raw gyro drifts), and maps device axes to screen axes
/// using the current interface orientation. Yaw is positive turning right,
/// pitch positive looking up.
class GyroStreamHandler: NSObject, FlutterStreamHandler {
  private let motion = CMMotionManager()
  private let queue: OperationQueue = {
    let q = OperationQueue()
    q.maxConcurrentOperationCount = 1
    return q
  }()
  private var sink: FlutterEventSink?
  private var lastTimestamp: TimeInterval = 0

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    guard motion.isDeviceMotionAvailable else {
      return FlutterError(code: "NO_GYRO", message: "This device has no gyroscope", details: nil)
    }
    sink = events
    lastTimestamp = 0
    motion.deviceMotionUpdateInterval = 1.0 / 200.0
    motion.startDeviceMotionUpdates(to: queue) { [weak self] data, _ in
      guard let self = self, let data = data else { return }
      let t = data.timestamp
      if self.lastTimestamp == 0 {
        self.lastTimestamp = t
        return
      }
      let dt = t - self.lastTimestamp
      self.lastTimestamp = t
      if dt <= 0 || dt > 0.1 { return }
      let wx = data.rotationRate.x
      let wy = data.rotationRate.y
      // Orientation and the event sink both belong to the main thread.
      DispatchQueue.main.async {
        guard let out = self.sink else { return }
        // Angular velocity about the screen's up and right axes. Device axes
        // are fixed to portrait: x right, y toward the top of the device.
        let wUp: Double
        let wRight: Double
        switch GyroStreamHandler.interfaceOrientation() {
        case .landscapeRight:  // home side on the right, top of device on the left
          wUp = wx; wRight = -wy
        case .landscapeLeft:  // top of device on the right
          wUp = -wx; wRight = wy
        case .portraitUpsideDown:
          wUp = -wy; wRight = -wx
        default:
          wUp = wy; wRight = wx
        }
        // Right-hand rule: +wUp swings the back camera left, +wRight tilts it up.
        out([-wUp * dt, wRight * dt, dt])
      }
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    motion.stopDeviceMotionUpdates()
    sink = nil
    return nil
  }

  private static func interfaceOrientation() -> UIInterfaceOrientation {
    if #available(iOS 13.0, *) {
      for scene in UIApplication.shared.connectedScenes {
        if let windowScene = scene as? UIWindowScene {
          return windowScene.interfaceOrientation
        }
      }
      return .landscapeRight
    }
    return UIApplication.shared.statusBarOrientation
  }
}
