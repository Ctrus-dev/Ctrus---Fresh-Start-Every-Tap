import ActivityKit
import AlarmKit
import Foundation
import OSLog
import SwiftUI
import UserNotifications

private let log = Logger(subsystem: "com.Ctrus.monitor", category: "AlarmScheduleUtil")

/// The AlarmKit side of Alarm mode: sets and cancels the system alarms that
/// ring with the app closed, the phone locked, on silent or in a Focus.
@available(iOS 26.0, *)
enum AlarmScheduleUtil {
  /// When the alarm and its spares ring, from its own time: every minute for
  /// half an hour, so it comes back if it's silenced some other way than the
  /// Ctrus — slid away with the app then closed, the side button, or its
  /// notification swiped off. Not closer together: each spare takes over
  /// from one still ringing, so the alarm would keep restarting on screen.
  static let spareOffsets: [TimeInterval] = Array(stride(from: 0, through: 30 * 60, by: 60))

  static var isAuthorized: Bool {
    AlarmManager.shared.authorizationState == .authorized
  }

  static func requestAuthorization() async -> Bool {
    switch AlarmManager.shared.authorizationState {
    case .authorized:
      return true
    case .denied:
      return false
    case .notDetermined:
      return (try? await AlarmManager.shared.requestAuthorization()) == .authorized
    @unknown default:
      return false
    }
  }

  /// How far ahead of now an alarm is set at the soonest. Setting one goes
  /// through AlarmKit one alarm at a time, so a date only a second away can
  /// already be gone by the time it gets there.
  private static let minimumLead: TimeInterval = 2

  /// A notification follows each of the first spares by this much. While an
  /// alarm sits on screen silenced — by the side button, or come up silent —
  /// iOS holds back the next spares for as long as the phone sleeps, and
  /// fires them all once the screen wakes. The notification is there to wake
  /// it.
  private static let wakeNotificationDelay: TimeInterval = 10
  // Only the first ones: they're pending from the night before, and an app
  // gets 64 at most, shared with the session reminders.
  private static let wakeNotificationCount = 20

  /// Sets the alarm at `date` plus its spares, and returns the ids it set.
  /// If AlarmKit refuses more, it keeps the ones it got.
  static func schedule(
    at date: Date,
    profileId: UUID,
    profileName: String,
    soundId: String,
    allowsSnooze: Bool
  ) async -> [UUID] {
    guard isAuthorized else {
      log.error("Not setting alarms for \(profileId, privacy: .public): no alarm access")
      return []
    }
    installSoundsIfNeeded()

    var ids: [UUID] = []
    for offset in spareOffsets {
      let id = UUID()
      let fireDate = max(date.addingTimeInterval(offset), Date().addingTimeInterval(minimumLead))
      do {
        _ = try await AlarmManager.shared.schedule(
          id: id,
          configuration: configuration(
            at: fireDate, profileId: profileId, profileName: profileName, soundId: soundId,
            allowsSnooze: allowsSnooze)
        )
        ids.append(id)
        if ids.count <= wakeNotificationCount {
          scheduleWakeNotification(
            for: id, at: fireDate.addingTimeInterval(wakeNotificationDelay),
            profileName: profileName)
        }
      } catch {
        log.error(
          "Stopped setting alarms at \(ids.count, privacy: .public) (\(fireDate, privacy: .public)): \(error, privacy: .public)"
        )
        break
      }
    }
    log.notice(
      "Set \(ids.count, privacy: .public) alarms for \(profileId, privacy: .public) from \(date, privacy: .public)"
    )
    return ids
  }

  private static var hasInstalledSounds = false

  /// Copies the tones to Library/Sounds. Alert sounds are looked for there as
  /// well as in the app, and one that isn't found plays the system's sound
  /// instead without a word.
  private static func installSoundsIfNeeded() {
    guard !hasInstalledSounds else { return }
    hasInstalledSounds = true

    let fileManager = FileManager.default
    guard
      let library = fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first,
      let bundled = Bundle.main.urls(forResourcesWithExtension: "caf", subdirectory: nil)
    else {
      return
    }

    let sounds = library.appendingPathComponent("Sounds", isDirectory: true)
    try? fileManager.createDirectory(at: sounds, withIntermediateDirectories: true)

    for source in bundled {
      let destination = sounds.appendingPathComponent(source.lastPathComponent)
      // Replaced every launch, so a tone changed in an update doesn't keep its old sound.
      try? fileManager.removeItem(at: destination)
      do {
        try fileManager.copyItem(at: source, to: destination)
      } catch {
        log.error(
          "Couldn't copy \(source.lastPathComponent, privacy: .public) to Library/Sounds: \(error, privacy: .public)"
        )
      }
    }
  }

  static var allAlarms: [Alarm] {
    (try? AlarmManager.shared.alarms) ?? []
  }

  /// Those of `ids` AlarmKit still has, set or ringing.
  static func alarms(withIds ids: [UUID]) -> [Alarm] {
    let wanted = Set(ids)
    return allAlarms.filter { wanted.contains($0.id) }
  }

  static func cancel(_ ids: [UUID]) {
    guard !ids.isEmpty else { return }
    log.notice("Cancelling \(ids.count, privacy: .public) alarms")
    let notificationIds = ids.map(wakeNotificationId)
    let notifications = UNUserNotificationCenter.current()
    notifications.removePendingNotificationRequests(withIdentifiers: notificationIds)
    notifications.removeDeliveredNotifications(withIdentifiers: notificationIds)
    for id in ids {
      // One that's ringing is stopped first, so it leaves the screen too.
      try? AlarmManager.shared.stop(id: id)
      try? AlarmManager.shared.cancel(id: id)
    }
  }

  private static func wakeNotificationId(for alarmId: UUID) -> String {
    "alarmWake.\(alarmId.uuidString)"
  }

  private static func scheduleWakeNotification(
    for alarmId: UUID, at date: Date, profileName: String
  ) {
    let content = UNMutableNotificationContent()
    content.title = profileName
    content.body = String(localized: "The alarm is still on. Scan your Ctrus to stop it.")
    // Through a Focus such as Sleep, which is on when the alarm rings.
    content.interruptionLevel = .timeSensitive

    let interval = max(1, date.timeIntervalSinceNow)
    let request = UNNotificationRequest(
      identifier: wakeNotificationId(for: alarmId),
      content: content,
      trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
    )
    UNUserNotificationCenter.current().add(request) { error in
      if let error {
        log.error("Couldn't set a wake notification: \(error, privacy: .public)")
      }
    }
  }

  private static func configuration(
    at date: Date,
    profileId: UUID,
    profileName: String,
    soundId: String,
    allowsSnooze: Bool
  ) -> AlarmManager.AlarmConfiguration<CtrusAlarmMetadata> {
    let title = LocalizedStringResource(stringLiteral: profileName)
    // Custom rather than the system's own countdown, which would only hold
    // back this alarm and leave the spares a minute behind it ringing.
    let snoozeButton =
      allowsSnooze
      ? AlarmButton(text: "Snooze", textColor: .white, systemImageName: "zzz") : nil
    let snoozeBehavior: AlarmPresentation.Alert.SecondaryButtonBehavior? =
      allowsSnooze ? .custom : nil

    let alert: AlarmPresentation.Alert
    if #available(iOS 26.1, *) {
      alert = AlarmPresentation.Alert(
        title: title,
        secondaryButton: snoozeButton,
        secondaryButtonBehavior: snoozeBehavior
      )
    } else {
      alert = AlarmPresentation.Alert(
        title: title,
        stopButton: AlarmButton(
          text: "Open Ctrus", textColor: .white, systemImageName: "lock.open"),
        secondaryButton: snoozeButton,
        secondaryButtonBehavior: snoozeBehavior
      )
    }

    let attributes = AlarmAttributes(
      presentation: AlarmPresentation(alert: alert),
      metadata: CtrusAlarmMetadata(profileId: profileId, profileName: profileName),
      tintColor: ThemeManager.shared.themeColor
    )

    return .alarm(
      schedule: .fixed(date),
      attributes: attributes,
      stopIntent: OpenAlarmProfileIntent(profileId: profileId.uuidString),
      secondaryIntent: allowsSnooze
        ? SnoozeAlarmProfileIntent(profileId: profileId.uuidString) : nil,
      sound: alertSound(for: soundId)
    )
  }

  private static func alertSound(for soundId: String) -> AlertConfiguration.AlertSound {
    // The same files the app plays while it's open, so the two sound alike.
    soundId == BlockedProfileSchedule.vibrateAlarmSound
      ? .named(WakeAlarmManager.silentSoundFile) : .named("\(soundId).caf")
  }
}
