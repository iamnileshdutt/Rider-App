import Flutter
import UIKit
import PushKit
import flutter_callkit_incoming

@main
@objc class AppDelegate: FlutterAppDelegate, PKPushRegistryDelegate {

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // Register for VoIP push notifications
    let voipRegistry = PKPushRegistry(queue: DispatchQueue.main)
    voipRegistry.delegate = self
    voipRegistry.desiredPushTypes = [PKPushType.voIP]

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // MARK: - PKPushRegistryDelegate

  func pushRegistry(
    _ registry: PKPushRegistry,
    didUpdate pushCredentials: PKPushCredentials,
    for type: PKPushType
  ) {
    let deviceToken = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
    print("VoIP push token: \(deviceToken)")
    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP(deviceToken)
  }

  func pushRegistry(
    _ registry: PKPushRegistry,
    didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType,
    completion: @escaping () -> Void
  ) {
    guard type == .voIP else {
      completion()
      return
    }

    let data = payload.dictionaryPayload
    let id = data["id"] as? String ?? UUID().uuidString
    let callerName = data["restaurantName"] as? String ?? "New Order"
    let orderType = data["orderType"] as? String ?? "Delivery"
    let handle = data["handle"] as? String ?? "order"

    let callKitData = flutter_callkit_incoming.Data(
      id: id,
      nameCaller: callerName,
      handle: handle,
      type: 0
    )
    callKitData.extra = [
      "orderId": id,
      "orderType": orderType,
      "restaurantName": callerName
    ]
    callKitData.ios = flutter_callkit_incoming.IOSParams()
    callKitData.ios.supportsVideo = false
    callKitData.ios.handleType = "generic"

    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.showCallkitIncoming(
      callKitData,
      fromPushKit: true
    )
    completion()
  }
}
