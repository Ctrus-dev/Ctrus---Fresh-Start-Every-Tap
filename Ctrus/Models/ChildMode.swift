import Foundation

enum AppMode: String, Codable {
  case normal
  case child
}

/// One of the parents' Ctrus tags — the master key for every profile in
/// child mode. Recognised by its UID only: a URL can be copied onto any tag.
struct ParentTag: Codable, Equatable, Hashable, Identifiable {
  var uid: String
  var url: String?
  var label: String

  var id: String { uid }
}

/// The optional child's Ctrus on a profile. Starts sessions; ends them only
/// when the profile allows it.
struct ChildTag: Codable, Equatable, Hashable {
  var uid: String
  var url: String?
}

struct TamperLogEntry: Codable, Equatable, Identifiable {
  enum Kind: String, Codable {
    case permissionRevoked
    case clockChanged
    case pinLockout
    case alarmAccessRevoked
    case liveActivitiesTurnedOff
    case timeSensitiveTurnedOff

    /// Grouped in the log under "Some permissions may have been turned off".
    var isPermission: Bool {
      switch self {
      case .permissionRevoked, .alarmAccessRevoked, .liveActivitiesTurnedOff,
        .timeSensitiveTurnedOff:
        return true
      case .clockChanged, .pinLockout:
        return false
      }
    }
  }

  var id = UUID()
  var type: Kind
  var at: Date
  /// How far the date moved away from real time; negative when moved back.
  var dateShift: TimeInterval?
  /// How long entering the parent code was locked for.
  var lockDuration: TimeInterval?
  /// The profile whose session was running at the time.
  var activeProfileName: String?

  var title: String {
    switch type {
    case .permissionRevoked: return String(localized: "Screen Time Access Turned Off")
    case .clockChanged: return String(localized: "Phone Date Changed")
    case .pinLockout: return String(localized: "5 Wrong Codes in a Row")
    case .alarmAccessRevoked: return String(localized: "Alarms Turned Off")
    case .liveActivitiesTurnedOff: return String(localized: "Live Activities Turned Off")
    case .timeSensitiveTurnedOff:
      return String(localized: "Time Sensitive Notifications Turned Off")
    }
  }

  /// Home's pill, for what isn't a permission; written as a sentence.
  var pillTitle: String {
    switch type {
    case .clockChanged:
      return String(localized: "HomePill.PhoneDateChanged", defaultValue: "Phone date changed")
    case .pinLockout:
      return String(localized: "HomePill.WrongCodes", defaultValue: "5 wrong codes in a row")
    default:
      return String(
        localized: "HomePill.SomePermissions",
        defaultValue: "Some permissions may have been turned off")
    }
  }

  /// The specifics of this entry, in a line.
  var summary: String? {
    switch type {
    case .clockChanged:
      guard let dateShift else { return nil }
      let amount = Self.formattedDuration(abs(dateShift))
      return dateShift > 0
        ? String(localized: "Moved forward by about \(amount)")
        : String(localized: "Moved back by about \(amount)")
    case .pinLockout:
      guard let lockDuration else { return nil }
      return String(localized: "Code entry locked for \(Self.formattedDuration(lockDuration))")
    case .permissionRevoked, .alarmAccessRevoked, .liveActivitiesTurnedOff,
      .timeSensitiveTurnedOff:
      return nil
    }
  }

  var explanation: String {
    switch type {
    case .permissionRevoked:
      return String(
        localized:
          "Ctrus lost its Screen Time access. While it's off, Ctrus can't block any apps.")
    case .clockChanged:
      return String(
        localized: "The phone's date or time was changed by hand, away from the real time.")
    case .pinLockout:
      return String(
        localized:
          "Someone entered the wrong parent code 5 times in a row, so entering it was locked for a while."
      )
    case .alarmAccessRevoked:
      return String(
        localized:
          "Ctrus's alarms were turned off in Settings. While they're off, Alarm mode's alarm can't ring."
      )
    case .liveActivitiesTurnedOff:
      return String(
        localized:
          "Live Activities were turned off for Ctrus. While they're off, Alarm mode's alarm can't show on the lock screen."
      )
    case .timeSensitiveTurnedOff:
      return String(
        localized:
          "Ctrus's Time Sensitive notifications were turned off. If the alarm is silenced with the side button, they're what brings it back, so without them it can stay silent until the phone is picked up."
      )
    }
  }

  private static func formattedDuration(_ interval: TimeInterval) -> String {
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .full
    formatter.allowedUnits = [.day, .hour, .minute]
    formatter.maximumUnitCount = 1
    return formatter.string(from: max(60, interval)) ?? ""
  }
}

// Kept in the App Group so the device monitor, which ends child-mode
// sessions while the app is closed, sees the same mode and log. The parent
// code and recovery key are not here — they live in the Keychain.
enum ChildModeStore {
  private static let suite = UserDefaults(suiteName: "group.mo.dev.Ctrus")!

  static let maxTamperLogEntries = 50

  private enum Key: String {
    case appMode
    case parentTags
    case tamperLog
    case tamperLogUnseen
    case unseenTamperEntryIds
    case lastKnownAlarmAccess
    case lastKnownLiveActivities
    case lastKnownTimeSensitive
  }

  static var appMode: AppMode {
    get {
      suite.string(forKey: Key.appMode.rawValue).flatMap(AppMode.init(rawValue:)) ?? .normal
    }
    set { suite.set(newValue.rawValue, forKey: Key.appMode.rawValue) }
  }

  static var isChildMode: Bool {
    appMode == .child
  }

  static var parentTags: [ParentTag] {
    get { decoded([ParentTag].self, forKey: .parentTags) ?? [] }
    set { encode(newValue, forKey: .parentTags) }
  }

  static var tamperLog: [TamperLogEntry] {
    get { decoded([TamperLogEntry].self, forKey: .tamperLog) ?? [] }
    set { encode(newValue, forKey: .tamperLog) }
  }

  static var tamperLogUnseen: Bool {
    get { suite.bool(forKey: Key.tamperLogUnseen.rawValue) }
    set {
      suite.set(newValue, forKey: Key.tamperLogUnseen.rawValue)
      if !newValue { unseenTamperEntryIds = [] }
    }
  }

  private static var unseenTamperEntryIds: [UUID] {
    get { decoded([UUID].self, forKey: .unseenTamperEntryIds) ?? [] }
    set { encode(newValue, forKey: .unseenTamperEntryIds) }
  }

  /// Entries logged since the parents last opened the log, oldest first.
  static var unseenTamperEntries: [TamperLogEntry] {
    guard isChildMode, tamperLogUnseen else { return [] }
    let ids = Set(unseenTamperEntryIds)
    // Logged before the ids were kept: only the latest is known to be new.
    guard !ids.isEmpty else { return tamperLog.last.map { [$0] } ?? [] }
    return tamperLog.filter { ids.contains($0.id) }
  }

  /// Lowercase hex with no separators, the one format both apps compare in.
  static func normalizedUID(_ uid: String) -> String {
    uid.lowercased().filter { $0.isHexDigit }
  }

  static func isParentTag(uid: String) -> Bool {
    let normalized = normalizedUID(uid)
    return parentTags.contains { normalizedUID($0.uid) == normalized }
  }

  static func logTamper(
    _ kind: TamperLogEntry.Kind,
    at date: Date = Date(),
    dateShift: TimeInterval? = nil,
    lockDuration: TimeInterval? = nil
  ) {
    guard isChildMode else { return }

    let activeProfileName = SharedData.getActiveSharedSession().flatMap {
      SharedData.snapshot(for: $0.blockedProfileId.uuidString)?.name
    }

    var log = tamperLog
    log.append(
      TamperLogEntry(
        type: kind,
        at: date,
        dateShift: dateShift,
        lockDuration: lockDuration,
        activeProfileName: activeProfileName
      ))
    if log.count > maxTamperLogEntries {
      log.removeFirst(log.count - maxTamperLogEntries)
    }
    tamperLog = log
    tamperLogUnseen = true
    unseenTamperEntryIds = Array(
      (unseenTamperEntryIds + [log[log.count - 1].id]).suffix(maxTamperLogEntries))
  }

  /// Logs Alarm mode's own permissions being turned off in Settings › Ctrus,
  /// once each time one goes from on to off — only noticed when the app is
  /// opened, like Screen Time access. Off while there's no Alarm mode
  /// profile isn't logged: nothing depends on it then.
  static func notePermissions(
    alarmAccess: Bool, liveActivities: Bool, hasAlarmProfiles: Bool
  ) {
    let wasAlarmAccess = suite.object(forKey: Key.lastKnownAlarmAccess.rawValue) as? Bool
    let wasLiveActivities = suite.object(forKey: Key.lastKnownLiveActivities.rawValue) as? Bool

    if hasAlarmProfiles {
      if wasAlarmAccess == true && !alarmAccess {
        logTamper(.alarmAccessRevoked)
      }
      if wasLiveActivities == true && !liveActivities {
        logTamper(.liveActivitiesTurnedOff)
      }
    }

    suite.set(alarmAccess, forKey: Key.lastKnownAlarmAccess.rawValue)
    suite.set(liveActivities, forKey: Key.lastKnownLiveActivities.rawValue)
  }

  /// Like `notePermissions`, for the notifications that wake the phone when
  /// iOS holds a silenced alarm back. Read on its own, as reading it is async.
  static func noteTimeSensitive(isOn: Bool, hasAlarmProfiles: Bool) {
    let wasOn = suite.object(forKey: Key.lastKnownTimeSensitive.rawValue) as? Bool
    if hasAlarmProfiles && wasOn == true && !isOn {
      logTamper(.timeSensitiveTurnedOff)
    }
    suite.set(isOn, forKey: Key.lastKnownTimeSensitive.rawValue)
  }

  /// Something still off with no entry left for it — the log was cleared, or
  /// it was off before child mode — gets one, so the log always has the
  /// button to turn it back on.
  static func logIfMissing(_ kind: TamperLogEntry.Kind) {
    guard isChildMode, !tamperLog.contains(where: { $0.type == kind }) else { return }
    logTamper(kind)
  }

  // A single watcher reads the clock only to spot date changes, so one change
  // is logged once rather than by every feature that later notices it.
  private static let clockWatch = TrustedClock(key: "clockWatch", defaults: suite)

  static func checkForClockChange() {
    let reading = clockWatch.read()
    if reading.clockJumped {
      logTamper(.clockChanged, dateShift: reading.dateShift)
    }
  }

  static func clearChildModeData() {
    appMode = .normal
    parentTags = []
    tamperLog = []
    tamperLogUnseen = false
  }

  private static func decoded<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
    guard let data = suite.data(forKey: key.rawValue) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  private static func encode<T: Encodable>(_ value: T, forKey key: Key) {
    if let data = try? JSONEncoder().encode(value) {
      suite.set(data, forKey: key.rawValue)
    }
  }
}
