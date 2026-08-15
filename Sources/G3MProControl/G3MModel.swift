import AppKit
import Foundation

struct G3MSnapshot: Sendable {
  let profile: [UInt8]
  let header: [UInt8]
  let profileIndex: UInt8
  let battery: Int?

  var sensorModel: UInt16 { UInt16(header[9]) | (UInt16(header[10]) << 8) }
  var dpiStep: Int { max(1, Int(header[11])) }
  var dpiBase: Int { Int(header[14]) | (Int(header[15]) << 8) }
  var stageCount: Int { min(7, max(1, Int(header[12]))) }
  var activeStage: Int { min(stageCount - 1, Int(profile[12])) }
  var pollingIndex: Int { min(4, Int(profile[11])) }
  var pollingRate: Int { [125, 250, 500, 1000, 2000][pollingIndex] }

  func recordBase(_ stage: Int) -> Int { 14 + stage * 9 }
  func isEnabled(_ stage: Int) -> Bool { profile[recordBase(stage)] != 0 }
  func rawDPI(_ stage: Int) -> Int {
    let base = recordBase(stage)
    return Int(profile[base + 2]) | (Int(profile[base + 3]) << 8)
  }
  func dpi(_ stage: Int) -> Int {
    let raw = rawDPI(stage)
    if sensorModel == 13093 {
      return raw > 48 ? dpiBase + 200 * (raw - 48) + 48 * dpiStep : dpiBase + raw * dpiStep
    }
    if sensorModel == 13193 || sensorModel == 13205 { return dpiBase + raw * dpiStep }
    return raw * dpiStep
  }
  func encodedDPI(_ dpi: Int) -> Int {
    let value = max(50, min(26_000, dpi))
    if sensorModel == 13093 {
      let threshold = dpiBase + 48 * dpiStep
      return value <= threshold
        ? max(0, Int((Double(value - dpiBase) / Double(dpiStep)).rounded()))
        : 48 + max(0, Int((Double(value - threshold) / 200).rounded()))
    }
    if sensorModel == 13193 || sensorModel == 13205 {
      return max(0, Int((Double(value - dpiBase) / Double(dpiStep)).rounded()))
    }
    return max(0, Int((Double(value) / Double(dpiStep)).rounded()))
  }
  func color(_ stage: Int) -> NSColor {
    let base = recordBase(stage)
    return NSColor(
      calibratedRed: CGFloat(profile[base + 6]) / 255,
      green: CGFloat(profile[base + 7]) / 255,
      blue: CGFloat(profile[base + 8]) / 255, alpha: 1)
  }
}

enum G3MProtocolError: LocalizedError, Sendable {
  case failed(String)
  var errorDescription: String? {
    if case .failed(let message) = self { return message }
    return nil
  }
}

extension Array where Element == UInt8 {
  mutating func setWordLE(_ value: Int, at index: Int) {
    self[index] = UInt8(value & 0xFF)
    self[index + 1] = UInt8((value >> 8) & 0xFF)
  }
}
