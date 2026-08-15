import Foundation

public struct BatterySample: Codable, Equatable, Sendable {
  public let date: Date
  public let percent: Int

  public init(date: Date, percent: Int) {
    self.date = date
    self.percent = percent
  }
}

public enum BatteryEstimateConfidence: String, Equatable, Sendable {
  case low
  case medium
  case high
}

public struct BatteryEstimate: Equatable, Sendable {
  public let percentPerHour: Double
  public let remainingTime: TimeInterval
  public let fullEndurance: TimeInterval
  public let observationDuration: TimeInterval
  public let observedDrop: Int
  public let confidence: BatteryEstimateConfidence
}

public enum BatteryEstimator {
  private static let historyWindow: TimeInterval = 30 * 24 * 3_600
  private static let minimumObservation: TimeInterval = 2 * 3_600
  private static let minimumPairDuration: TimeInterval = 30 * 60
  private static let minimumDrop = 3
  private static let minimumPairDrop = 2
  private static let minimumRate = 0.05
  private static let maximumRate = 25.0

  public static func estimate(
    samples: [BatterySample],
    current: Int,
    now: Date = Date()
  ) -> BatteryEstimate? {
    let currentPercent = min(100, max(0, current))
    var normalized = normalizedSamples(samples, now: now)

    if let last = normalized.last {
      if now.timeIntervalSince(last.date) >= 1 || last.percent != currentPercent {
        normalized.append(BatterySample(date: now, percent: currentPercent))
        normalized = collapseNearbyEqualSamples(normalized)
      }
    } else {
      normalized = [BatterySample(date: now, percent: currentPercent)]
    }

    guard normalized.count >= 2 else { return nil }

    var cycleStart = 0
    for index in 1..<normalized.count {
      if normalized[index].percent >= normalized[index - 1].percent + 2 {
        cycleStart = index
      }
    }
    let cycle = Array(normalized[cycleStart...])
    guard let first = cycle.first, let last = cycle.last else { return nil }

    let observationDuration = last.date.timeIntervalSince(first.date)
    let observedDrop = (cycle.map(\.percent).max() ?? currentPercent) - currentPercent
    guard observationDuration >= minimumObservation, observedDrop >= minimumDrop else {
      return nil
    }

    var rates: [Double] = []
    for olderIndex in 0..<(cycle.count - 1) {
      for newerIndex in (olderIndex + 1)..<cycle.count {
        let duration = cycle[newerIndex].date.timeIntervalSince(cycle[olderIndex].date)
        let drop = cycle[olderIndex].percent - cycle[newerIndex].percent
        guard duration >= minimumPairDuration, drop >= minimumPairDrop else { continue }

        let rate = Double(drop) / (duration / 3_600)
        if rate >= minimumRate, rate <= maximumRate {
          rates.append(rate)
        }
      }
    }

    guard let percentPerHour = median(rates) else { return nil }
    let fullEndurance = 100 / percentPerHour * 3_600
    let remainingTime = Double(currentPercent) / percentPerHour * 3_600
    let confidence: BatteryEstimateConfidence
    if observedDrop >= 15, observationDuration >= 24 * 3_600 {
      confidence = .high
    } else if observedDrop >= 7, observationDuration >= 8 * 3_600 {
      confidence = .medium
    } else {
      confidence = .low
    }

    return BatteryEstimate(
      percentPerHour: percentPerHour,
      remainingTime: remainingTime,
      fullEndurance: fullEndurance,
      observationDuration: observationDuration,
      observedDrop: observedDrop,
      confidence: confidence
    )
  }

  private static func normalizedSamples(_ samples: [BatterySample], now: Date) -> [BatterySample] {
    let cutoff = now.addingTimeInterval(-historyWindow)
    let valid =
      samples
      .filter { $0.date >= cutoff && $0.date <= now }
      .map { BatterySample(date: $0.date, percent: min(100, max(0, $0.percent))) }
      .sorted { $0.date < $1.date }
    return collapseNearbyEqualSamples(valid)
  }

  private static func collapseNearbyEqualSamples(_ samples: [BatterySample]) -> [BatterySample] {
    var result: [BatterySample] = []
    for sample in samples {
      if let last = result.last,
        last.percent == sample.percent,
        sample.date.timeIntervalSince(last.date) < 10 * 60
      {
        continue
      }
      result.append(sample)
    }
    return result
  }

  private static func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    if sorted.count.isMultiple(of: 2) {
      return (sorted[middle - 1] + sorted[middle]) / 2
    }
    return sorted[middle]
  }
}

public enum BatteryDurationFormatter {
  public static func string(seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds > 0 else { return "—" }
    let totalHours = max(1, Int((seconds / 3_600).rounded()))
    guard totalHours >= 24 else { return "\(totalHours) 小时" }

    let days = totalHours / 24
    let hours = totalHours % 24
    if days < 7, hours > 0 {
      return "\(days) 天 \(hours) 小时"
    }
    return "\(days) 天"
  }
}
