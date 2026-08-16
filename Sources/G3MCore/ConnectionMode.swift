public enum G3MConnectionMode: Equatable, Sendable {
  case disconnected
  case bluetooth(deviceName: String)
  case receiver

  public var supportsConfiguration: Bool {
    self == .receiver
  }

  public static func resolve(
    receiverConnected: Bool,
    bluetoothDeviceName: String?
  ) -> Self {
    if receiverConnected {
      return .receiver
    }
    if let bluetoothDeviceName {
      return .bluetooth(deviceName: bluetoothDeviceName)
    }
    return .disconnected
  }
}
