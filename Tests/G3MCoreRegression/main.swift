import Foundation
import G3MCore

private let hour: TimeInterval = 3_600
private var failures: [String] = []

@MainActor
private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
  if !condition() { failures.append(message) }
}

@MainActor
private func expectClose(_ actual: Double, _ expected: Double, accuracy: Double, _ message: String)
{
  expect(abs(actual - expected) <= accuracy, "\(message): expected \(expected), got \(actual)")
}

@MainActor
private func testMixedUseEstimate() {
  let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
  let now = start.addingTimeInterval(12 * hour)
  let estimate = BatteryEstimator.estimate(
    samples: [
      BatterySample(date: start, percent: 40),
      BatterySample(date: now, percent: 30),
    ], current: 30, now: now)

  guard let estimate else {
    failures.append("12-hour mixed-use estimate was unexpectedly nil")
    return
  }
  expectClose(estimate.percentPerHour, 10.0 / 12.0, accuracy: 0.0001, "discharge rate")
  expectClose(estimate.fullEndurance, 120 * hour, accuracy: 1, "full endurance")
  expectClose(estimate.remainingTime, 36 * hour, accuracy: 1, "remaining time")
  expect(estimate.observedDrop == 10, "observed drop should be 10%")
  expect(estimate.observationDuration == 12 * hour, "observation should span 12 hours")
}

@MainActor
private func testInsufficientObservation() {
  let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
  let now = start.addingTimeInterval(hour)
  let estimate = BatteryEstimator.estimate(
    samples: [
      BatterySample(date: start, percent: 50),
      BatterySample(date: now, percent: 47),
    ], current: 47, now: now)
  expect(estimate == nil, "one hour must not be enough for an estimate")
}

@MainActor
private func testChargingReset() {
  let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
  let now = start.addingTimeInterval(10 * hour)
  let estimate = BatteryEstimator.estimate(
    samples: [
      BatterySample(date: start, percent: 40),
      BatterySample(date: start.addingTimeInterval(6 * hour), percent: 35),
      BatterySample(date: start.addingTimeInterval(7 * hour), percent: 80),
      BatterySample(date: now, percent: 78),
    ], current: 78, now: now)
  expect(estimate == nil, "charging must begin a fresh discharge cycle")
}

@MainActor
private func testGaugeBounce() {
  let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
  let now = start.addingTimeInterval(6 * hour)
  let estimate = BatteryEstimator.estimate(
    samples: [
      BatterySample(date: start, percent: 60),
      BatterySample(date: start.addingTimeInterval(hour), percent: 59),
      BatterySample(date: start.addingTimeInterval(2 * hour), percent: 60),
      BatterySample(date: now, percent: 56),
    ], current: 56, now: now)
  guard let estimate else {
    failures.append("1% gauge bounce incorrectly reset the cycle")
    return
  }
  expect(estimate.observationDuration == 6 * hour, "gauge bounce should retain the full cycle")
  expect(estimate.observedDrop == 4, "gauge bounce cycle should observe a 4% drop")
}

@MainActor
private func testDurationFormatting() {
  expect(BatteryDurationFormatter.string(seconds: 8 * hour) == "8 小时", "hour formatting")
  expect(BatteryDurationFormatter.string(seconds: 36 * hour) == "1 天 12 小时", "day-hour formatting")
  expect(BatteryDurationFormatter.string(seconds: 120 * hour) == "5 天", "whole-day formatting")
}

@MainActor
private func testConnectionResolution() {
  let receiver = G3MConnectionMode.resolve(
    receiverConnected: true,
    bluetoothDeviceName: "G3M Pro"
  )
  expect(receiver == .receiver, "receiver must take priority over Bluetooth")
  expect(receiver.supportsConfiguration, "receiver should support configuration")

  let bluetooth = G3MConnectionMode.resolve(
    receiverConnected: false,
    bluetoothDeviceName: "G3M Pro"
  )
  expect(bluetooth == .bluetooth(deviceName: "G3M Pro"), "Bluetooth device should be retained")
  expect(!bluetooth.supportsConfiguration, "Bluetooth must remain read-only")

  let disconnected = G3MConnectionMode.resolve(
    receiverConnected: false,
    bluetoothDeviceName: nil
  )
  expect(disconnected == .disconnected, "missing transports should resolve to disconnected")
  expect(!disconnected.supportsConfiguration, "disconnected mode must not expose configuration")
}

testMixedUseEstimate()
testInsufficientObservation()
testChargingReset()
testGaugeBounce()
testDurationFormatting()
testConnectionResolution()

if failures.isEmpty {
  print("G3M core regression: PASS")
} else {
  for failure in failures {
    FileHandle.standardError.write(Data(("FAIL: \(failure)\n").utf8))
  }
  exit(1)
}
