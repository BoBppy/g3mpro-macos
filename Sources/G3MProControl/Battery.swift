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

@MainActor
final class BLEBatteryMonitor: NSObject, @preconcurrency CBCentralManagerDelegate,
  @preconcurrency CBPeripheralDelegate
{
  private var central: CBCentralManager!
  private var peripheral: CBPeripheral?
  private let service = CBUUID(string: "180F"), level = CBUUID(string: "2A19")
  var update: ((Int?) -> Void)?
  override init() {
    super.init()
    central = CBCentralManager(delegate: self, queue: .main)
  }
  func refresh() {
    guard central.state == .poweredOn else { return }
    for item in central.retrieveConnectedPeripherals(withServices: [service]) where matches(item) {
      attach(item)
      return
    }
  }
  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    if central.state == .poweredOn { refresh() }
  }
  private func matches(_ item: CBPeripheral) -> Bool {
    let name = (item.name ?? "").lowercased()
    return name.contains("g3m") || name.contains("hecate")
  }
  private func attach(_ item: CBPeripheral) {
    peripheral = item
    item.delegate = self
    item.state == .connected ? item.discoverServices([service]) : central.connect(item)
  }
  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    peripheral.discoverServices([service])
  }
  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    for service in peripheral.services ?? [] {
      peripheral.discoverCharacteristics([level], for: service)
    }
  }
  func peripheral(
    _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
  ) {
    for item in service.characteristics ?? [] where item.uuid == level {
      peripheral.readValue(for: item)
    }
  }
  func peripheral(
    _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
  ) {
    if let value = characteristic.value?.first { update?(min(100, Int(value))) }
  }
}
