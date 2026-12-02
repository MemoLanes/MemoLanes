import Flutter
import TraceletSDK

final class TraceletRecordingPlugin: NSObject, FlutterPlugin {
  static func register(with registry: FlutterPluginRegistry) {
    let key = "MemoLanesTraceletRecording"
    guard !registry.hasPlugin(key), let registrar = registry.registrar(forPlugin: key) else {
      return
    }
    register(with: registrar)
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.memolanes/tracelet_recording",
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(TraceletRecordingPlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "isRecordingRestored" else {
      result(FlutterMethodNotImplemented)
      return
    }
    let sdk = TraceletSdk.shared
    // The SDK persists its state flags across launches. Verify that this
    // process has a running location engine before Flutter adopts it.
    guard let state = sdk.stateManager, sdk.locationEngine?.isTracking == true else {
      result(false)
      return
    }
    result(state.enabled && state.didLaunchInBackground && state.sessionTrackingMode == .continuous)
  }
}
