import Foundation

/// All mutable state and stderr writes are serialized, including timer callbacks during Apple OCR.
final class PlanProgress: @unchecked Sendable {
  private let lock = NSLock()
  private let started = ProcessInfo.processInfo.systemUptime
  private var stageStarted = ProcessInfo.processInfo.systemUptime
  private var stage = "Starting"
  private var stopped = false
  private let quiet: Bool
  private var timer: DispatchSourceTimer?

  init(quiet: Bool) {
    self.quiet = quiet
    if !quiet {
      let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
      timer.schedule(deadline: .now() + 10, repeating: 10)
      timer.setEventHandler { [weak self] in self?.heartbeat() }
      self.timer = timer
      timer.resume()
    }
  }

  func update(_ message: String) {
    guard !quiet else { return }
    lock.withLock {
      guard !stopped else { return }
      // Filenames can contain terminal controls or newlines; never emit those literally.
      stage = String(
        message.unicodeScalars.map {
          CharacterSet.controlCharacters.contains($0) ? " " : Character($0)
        })
      stageStarted = ProcessInfo.processInfo.systemUptime
      write(stage)
    }
  }

  func stop() {
    lock.withLock {
      stopped = true
      timer?.cancel()
      timer = nil
    }
  }

  private func heartbeat() {
    lock.withLock {
      guard !stopped else { return }
      let seconds = Int(ProcessInfo.processInfo.systemUptime - stageStarted)
      write("\(stage) (still working; \(seconds)s in this stage)")
    }
  }

  private func write(_ message: String) {
    let seconds = Int(ProcessInfo.processInfo.systemUptime - started)
    try? FileHandle.standardError.write(contentsOf: Data("[\(seconds)s] \(message)\n".utf8))
  }
}
