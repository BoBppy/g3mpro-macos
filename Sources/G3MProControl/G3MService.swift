import CHIDBridge
import Foundation

@MainActor
final class G3MService {
  // hidapi's Darwin backend attaches IOHIDManager sources to the calling
  // run loop. Keep every HID call on AppKit's long-lived main run loop;
  // dispatching enumeration to a temporary GCD worker can invalidate those
  // sources on macOS 26 and trigger a CF pointer-authentication trap.
  func readSnapshot(_ completion: (Result<G3MSnapshot, G3MProtocolError>) -> Void) {
    var profile = [UInt8](repeating: 0, count: 84)
    var header = [UInt8](repeating: 0, count: 34)
    var index: UInt8 = 0
    var battery: UInt8 = 0xFF
    var error = [CChar](repeating: 0, count: 512)
    let code = profile.withUnsafeMutableBufferPointer { p in
      header.withUnsafeMutableBufferPointer { h in
        g3m_read_snapshot(p.baseAddress, h.baseAddress, &index, &battery, &error, error.count)
      }
    }
    if code == G3M_OK {
      completion(
        .success(
          .init(
            profile: profile, header: header, profileIndex: index,
            battery: battery <= 100 ? Int(battery) : nil)))
    } else {
      completion(.failure(.failed(Self.message(error, code: code))))
    }
  }

  func setStage(_ stage: Int, completion: (Result<Void, G3MProtocolError>) -> Void) {
    runtime(
      { error in g3m_set_active_stage(UInt8(stage), &error, error.count) }, completion: completion)
  }

  func setRate(_ index: Int, completion: (Result<Void, G3MProtocolError>) -> Void) {
    runtime(
      { error in g3m_set_polling_rate(UInt8(index), &error, error.count) }, completion: completion)
  }

  private func runtime(
    _ operation: (inout [CChar]) -> Int32,
    completion: (Result<Void, G3MProtocolError>) -> Void
  ) {
    var error = [CChar](repeating: 0, count: 512)
    let code = operation(&error)
    completion(code == G3M_OK ? .success(()) : .failure(.failed(Self.message(error, code: code))))
  }

  func writeProfile(
    _ profile: [UInt8], index: UInt8, backupProfile: [UInt8],
    completion: (Result<[UInt8], G3MProtocolError>) -> Void
  ) {
    do { try Self.backup(backupProfile, index: index) } catch {
      completion(.failure(.failed("保存写入前备份失败：\(error.localizedDescription)")))
      return
    }
    var source = profile
    var readback = [UInt8](repeating: 0, count: 84)
    var error = [CChar](repeating: 0, count: 512)
    let code = source.withUnsafeMutableBufferPointer { input in
      readback.withUnsafeMutableBufferPointer { output in
        g3m_write_profile_verified(
          input.baseAddress, index, output.baseAddress, &error, error.count)
      }
    }
    if code == G3M_OK {
      completion(.success(readback))
    } else {
      completion(.failure(.failed(Self.message(error, code: code))))
    }
  }

  func startStageButtonMonitor(completion: (Result<Int, G3MProtocolError>) -> Void) {
    var slot: UInt8 = 0
    var error = [CChar](repeating: 0, count: 512)
    let code = g3m_stage_button_monitor_start(&slot, &error, error.count)
    completion(
      code == G3M_OK
        ? .success(Int(slot))
        : .failure(.failed(Self.message(error, code: code))))
  }

  func pollStageButton() -> Result<Bool, G3MProtocolError> {
    var error = [CChar](repeating: 0, count: 512)
    let code = g3m_stage_button_monitor_poll(&error, error.count)
    if code >= 0 { return .success(code == 1) }
    return .failure(.failed(Self.message(error, code: code)))
  }

  func stopStageButtonMonitor() -> String? {
    var error = [CChar](repeating: 0, count: 512)
    let code = g3m_stage_button_monitor_stop(&error, error.count)
    return code == G3M_OK ? nil : Self.message(error, code: code)
  }

  private static func message(_ buffer: [CChar], code: Int32) -> String {
    let message = buffer.withUnsafeBufferPointer { ptr in
      ptr.baseAddress.map(String.init(cString:)) ?? ""
    }
    if !message.isEmpty { return message }
    return "设备通信失败（\(code)）"
  }

  private static func backup(_ profile: [UInt8], index: UInt8) throws {
    let fm = FileManager.default
    let root = try fm.url(
      for: .applicationSupportDirectory, in: .userDomainMask,
      appropriateFor: nil, create: true
    )
    .appendingPathComponent("G3M Pro Control/Backups", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let formatter = ISO8601DateFormatter()
    let safeDate = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
    var bytes = [index]
    bytes.append(contentsOf: profile)
    try Data(bytes).write(
      to: root.appendingPathComponent("profile-\(safeDate).bin"), options: .atomic)
  }
}
