@preconcurrency import CoreBluetooth
import Foundation
import G3MCore

struct BatteryPresentation {
  let detail: String
  let tooltip: String
}

final class BatteryHistory {
  private let key = "G3MProBatteryHistory.v2"
  private var samples: [BatterySample] = []

  init() {
    if let data = UserDefaults.standard.data(forKey: key),
      let decoded = try? JSONDecoder().decode([BatterySample].self, from: data)
    {
      samples = decoded
    }
  }

  func add(_ percent: Int) {
    let now = Date()
    let value = min(100, max(0, percent))
    if let last = samples.last,
      now.timeIntervalSince(last.date) < 600,
      last.percent == value
    {
      return
    }
    samples.append(.init(date: now, percent: value))
    samples = Array(samples.filter { now.timeIntervalSince($0.date) < 2_592_000 }.suffix(500))
    if let data = try? JSONEncoder().encode(samples) {
      UserDefaults.standard.set(data, forKey: key)
    }
  }

  func presentation(for current: Int, now: Date = Date()) -> BatteryPresentation {
    guard let estimate = BatteryEstimator.estimate(samples: samples, current: current, now: now)
    else {
      return BatteryPresentation(
        detail: "正在积累综合耗电数据\n需观察至少 2 小时并下降 3%",
        tooltip: "综合续航包含实际使用、待机和鼠标休眠；当前样本尚不足以稳定估算。"
      )
    }

    let remaining = BatteryDurationFormatter.string(seconds: estimate.remainingTime)
    let full = BatteryDurationFormatter.string(seconds: estimate.fullEndurance)
    let observed = BatteryDurationFormatter.string(seconds: estimate.observationDuration)
    let confidence: String
    switch estimate.confidence {
    case .low: confidence = "初步"
    case .medium: confidence = "中等"
    case .high: confidence = "较高"
    }
    return BatteryPresentation(
      detail: "可用时长约 \(remaining)\n综合续航约 \(full) · 含待机",
      tooltip:
        "按最近一次放电周期的综合耗电估算，包含使用、待机和休眠。已观察 \(observed)，电量下降 \(estimate.observedDrop)%，估算可信度：\(confidence)。"
    )
  }
}

struct BLEMouseSnapshot: Equatable, Sendable {
  let identifier: UUID
  let name: String
  let battery: Int?
}

enum BLEBatteryMonitorState: Equatable, Sendable {
  case unavailable
  case searching
  case disconnected
  case connected(BLEMouseSnapshot)
}

@MainActor
final class BLEBatteryMonitor: NSObject, @preconcurrency CBCentralManagerDelegate,
  @preconcurrency CBPeripheralDelegate
{
  private var central: CBCentralManager!
  private var peripheral: CBPeripheral?
  private var scanTimeout: Timer?
  private var lastBattery: Int?
  private let service = CBUUID(string: "180F"), level = CBUUID(string: "2A19")

  private(set) var state: BLEBatteryMonitorState = .unavailable
  var stateChanged: ((BLEBatteryMonitorState) -> Void)?

  override init() {
    super.init()
    central = CBCentralManager(
      delegate: self,
      queue: .main,
      options: [CBCentralManagerOptionShowPowerAlertKey: false]
    )
  }

  func refresh() {
    guard central.state == .poweredOn else {
      setState(.unavailable)
      return
    }

    if let item = central.retrieveConnectedPeripherals(withServices: [service]).first(
      where: matches)
    {
      attach(item)
      return
    }

    beginScan()
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    switch central.state {
    case .poweredOn:
      refresh()
    case .poweredOff, .resetting, .unauthorized, .unsupported, .unknown:
      stopScan()
      peripheral = nil
      lastBattery = nil
      setState(.unavailable)
    @unknown default:
      stopScan()
      peripheral = nil
      lastBattery = nil
      setState(.unavailable)
    }
  }

  private func matches(_ item: CBPeripheral) -> Bool {
    let name = (item.name ?? "").lowercased()
    return name.contains("g3m") || name.contains("hecate")
  }

  private func beginScan() {
    stopScan()
    setState(.searching)
    central.scanForPeripherals(
      withServices: nil,
      options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
    )
    scanTimeout = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.peripheral == nil else { return }
        self.stopScan()
        self.setState(.disconnected)
      }
    }
  }

  private func stopScan() {
    if central?.isScanning == true {
      central.stopScan()
    }
    scanTimeout?.invalidate()
    scanTimeout = nil
  }

  private func attach(_ item: CBPeripheral) {
    stopScan()
    if peripheral?.identifier != item.identifier {
      lastBattery = nil
    }
    peripheral = item
    item.delegate = self
    if item.state == .connected {
      publishConnected(item)
      item.discoverServices([service])
    } else {
      setState(.searching)
      central.connect(item)
      scanTimeout = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.peripheral?.state != .connected else { return }
          if let peripheral = self.peripheral {
            self.central.cancelPeripheralConnection(peripheral)
          }
          self.peripheral = nil
          self.lastBattery = nil
          self.setState(.disconnected)
        }
      }
    }
  }

  private func publishConnected(_ item: CBPeripheral) {
    setState(
      .connected(
        .init(
          identifier: item.identifier,
          name: item.name ?? "HECATE G3M PRO",
          battery: lastBattery
        )
      )
    )
  }

  private func setState(_ value: BLEBatteryMonitorState) {
    guard state != value else { return }
    state = value
    stateChanged?(value)
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi _: NSNumber
  ) {
    guard matches(peripheral) else { return }
    attach(peripheral)
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    guard peripheral.identifier == self.peripheral?.identifier else { return }
    scanTimeout?.invalidate()
    scanTimeout = nil
    publishConnected(peripheral)
    peripheral.discoverServices([service])
  }

  func centralManager(
    _ central: CBCentralManager,
    didFailToConnect peripheral: CBPeripheral,
    error: Error?
  ) {
    guard peripheral.identifier == self.peripheral?.identifier else { return }
    stopScan()
    NSLog(
      "G3M Pro Control: Bluetooth connection failed: %@", error?.localizedDescription ?? "unknown")
    self.peripheral = nil
    lastBattery = nil
    setState(.disconnected)
  }

  func centralManager(
    _ central: CBCentralManager,
    didDisconnectPeripheral peripheral: CBPeripheral,
    timestamp: CFAbsoluteTime,
    isReconnecting: Bool,
    error: Error?
  ) {
    guard peripheral.identifier == self.peripheral?.identifier else { return }
    stopScan()
    if let error {
      NSLog("G3M Pro Control: Bluetooth disconnected: %@", error.localizedDescription)
    }
    self.peripheral = nil
    lastBattery = nil
    setState(.disconnected)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    if let error {
      NSLog("G3M Pro Control: Battery Service discovery failed: %@", error.localizedDescription)
      return
    }
    for service in peripheral.services ?? [] where service.uuid == self.service {
      peripheral.discoverCharacteristics([level], for: service)
    }
  }

  func peripheral(
    _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
  ) {
    if let error {
      NSLog(
        "G3M Pro Control: battery characteristic discovery failed: %@", error.localizedDescription)
      return
    }
    for item in service.characteristics ?? [] where item.uuid == level {
      peripheral.readValue(for: item)
      if item.properties.contains(.notify) || item.properties.contains(.indicate) {
        peripheral.setNotifyValue(true, for: item)
      }
    }
  }

  func peripheral(
    _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
  ) {
    guard error == nil, characteristic.uuid == level,
      let value = characteristic.value?.first
    else { return }
    lastBattery = min(100, Int(value))
    publishConnected(peripheral)
  }
}
