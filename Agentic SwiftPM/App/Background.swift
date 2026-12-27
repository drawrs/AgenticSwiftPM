import BackgroundTasks
import SwiftUI
import UserNotifications

/// Keeps AI tasks going after the student leaves the app, and says how they ended.
final class Background {
  private unowned let library: Library
  private var requested: String?
  private var task: BGContinuedProcessingTask?
  private var ticker: Task<Void, Never>?
  /// The short extension used when the system won't give a continued task.
  private var grace = UIBackgroundTaskIdentifier.invalid
  private var granted: Bool { task != nil || grace != .invalid }

  init(_ library: Library) {
    self.library = library
  }

  /// The library keeps this object alive through `prepare`.
  func install() {
    library.prepare = { space in
      space.background = self.granted
      space.onStart = { self.begin() }
      space.onStop = { [weak space] in
        if let space { self.notify(space) }
        self.finishIfIdle()
      }
    }
    observe(UIApplication.didEnterBackgroundNotification) { self.startGrace() }
    observe(UIApplication.willEnterForegroundNotification) { self.endGrace() }
  }

  private func observe(_ name: Notification.Name, _ action: @escaping () -> Void) {
    _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { action() }
    }
  }

  private func update() {
    for space in library.opened { space.background = granted }
  }

  /// The system only accepts a continued task while the app is in front.
  private func begin() {
    guard requested == nil, task == nil, UIApplication.shared.applicationState == .active,
      let bundle = Bundle.main.bundleIdentifier
    else { return }
    // The system asks the student only the first time.
    Task { try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    let id = bundle + ".task." + UUID().uuidString
    let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) {
      guard let task = $0 as? BGContinuedProcessingTask else { return }
      self.run(task)
    }
    guard registered else { return }
    requested = id
    let request = BGContinuedProcessingTaskRequest(
      identifier: id, title: "Working on your app", subtitle: "Waiting for the AI")
    request.strategy = .fail
    Task {
      do { try await BGTaskScheduler.shared.submitTaskRequest(request) } catch {
        // Not available, for example in Simulator. The grace period still applies.
        if requested == id { requested = nil }
      }
    }
  }

  private func run(_ task: BGContinuedProcessingTask) {
    guard task.identifier == requested else { return task.setTaskCompleted(success: true) }
    requested = nil
    self.task = task
    task.expirationHandler = { @Sendable in Task { @MainActor in self.expire() } }
    update()
    // The system expires tasks that look stuck, and nobody knows how long the AI will take.
    task.progress.totalUnitCount = 10_000
    ticker = Task {
      while !Task.isCancelled {
        if let space = library.opened.first(where: { $0.job != nil }) {
          task.updateTitle(
            "Working on \(space.title)",
            subtitle: space.activity.isEmpty ? "Waiting for the AI" : space.activity)
        }
        let left = task.progress.totalUnitCount - task.progress.completedUnitCount
        if left > 1 { task.progress.completedUnitCount += max(1, left / 200) }
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  /// The student stopped the system banner, or the system needs the resources.
  /// The job is not cancelled: it waits and carries on when the student returns.
  private func expire() {
    end(success: false)
  }

  private func end(success: Bool) {
    ticker?.cancel()
    ticker = nil
    task?.setTaskCompleted(success: success)
    task = nil
    update()
  }

  private func finishIfIdle() {
    guard !library.opened.contains(where: { $0.job != nil }) else { return }
    if let requested { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: requested) }
    requested = nil
    end(success: true)
    endGrace()
  }

  private func startGrace() {
    guard task == nil, grace == .invalid, library.opened.contains(where: { $0.job != nil }) else {
      return
    }
    grace = UIApplication.shared.beginBackgroundTask { self.endGrace() }
    update()
  }

  private func endGrace() {
    guard grace != .invalid else { return }
    UIApplication.shared.endBackgroundTask(grace)
    grace = .invalid
    update()
  }

  private func notify(_ space: Workspace) {
    guard UIApplication.shared.applicationState != .active else { return }
    let content = UNMutableNotificationContent()
    content.title = space.title
    content.body =
      space.paused != nil
      ? "Your AI task needs your attention."
      : space.waiting.isEmpty ? "Your AI task is done." : "Open the app to continue your tasks."
    content.sound = .default
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: space.id.uuidString, content: content, trigger: nil))
  }
}
