import AVFoundation
import ActivityKit
import AudioToolbox
import CallKit
import CoreHaptics
import Foundation
import OSLog
import SwiftUI
import UIKit
import UserNotifications

private let log = Logger(subsystem: "com.Ctrus.monitor", category: "WakeAlarmManager")

/// Alarm mode's alarm, from the night before to the Ctrus tap.
///
/// The system alarm for a profile's next session is set ahead of time, from
/// the app: sessions start inside the Screen Time extension, with the app
/// closed, where AlarmKit can't be relied on. Once the alarm is due, the
/// sound carries on inside the app until the session ends; whenever the app
/// is left, the system alarm takes over straight away.
final class WakeAlarmManager: ObservableObject {
  static let shared = WakeAlarmManager()

  static let silentSoundFile = "alarm_silence.caf"
  /// How long after its alarm an occurrence that never got a session is
  /// still started by the app (StrategyManager), so the alarm can't be
  /// silenced just by opening it. About as long as the spares ring.
  static let missedSessionGrace: TimeInterval = 30 * 60
  // While it rings in the app, the system alarms are held this far ahead,
  // moved every 30 seconds.
  private static let inAppSparesLead: TimeInterval = 60
  // Below this the app's sound is too quiet to count, and the system alarm,
  // which has its own volume, rings instead.
  private static let minimumInAppVolume: Float = 0.25
  // During a call (an emergency one, say) the alarm is held back this far,
  // again and again while the app can tell the call is still going.
  private static let callHold: TimeInterval = 5 * 60
  // How long after the app is left a call that starts still holds it back.
  private static let leaveCallWatch: TimeInterval = 20
  // How long after the app is left the system alarm comes back. Not sooner:
  // leaving is often followed by the side button, and an alarm that comes up
  // within a second of it can come up silent, and stay that way.
  private static let leaveHandOffDelay: TimeInterval = 5

  /// Sounds offered for the alarm. Each tone is under 30 seconds, the most
  /// AlarmKit plays.
  static let availableSounds =
    BlockedProfileSchedule.alarmToneIds + [BlockedProfileSchedule.vibrateAlarmSound]

  static func soundTitle(for soundId: String) -> String {
    switch soundId {
    case "ctrus_morning": return String(localized: "Morning")
    case "ctrus_lumen": return String(localized: "Lumen")
    case "ctrus_lagoon": return String(localized: "Lagoon")
    case "ctrus_daybreak": return String(localized: "Daybreak")
    case "ctrus_timber": return String(localized: "Timber")
    case "ctrus_serenade": return String(localized: "Serenade")
    case "ctrus_arcade": return String(localized: "Arcade")
    case "ctrus_groove": return String(localized: "Groove")
    case "ctrus_oldclock": return String(localized: "Old Clock")
    case "ctrus_birdsong": return String(localized: "Birdsong")
    case BlockedProfileSchedule.vibrateAlarmSound: return String(localized: "Vibrate only")
    default: return soundId
    }
  }

  /// The shared session, unless it has already ended: one can be left
  /// behind with its end time set, and its alarm mustn't ring on.
  static var runningSession: SharedData.SessionSnapshot? {
    guard let session = SharedData.getActiveSharedSession(), session.endTime == nil else {
      return nil
    }
    return session
  }

  static func isAlarmProfile(_ strategyId: String?) -> Bool {
    strategyId == AlarmBlockingStrategy.id
  }

  static let alarmAccessDeniedMessage = String(
    localized:
      "Without alarm access, Alarm mode can't work. You can turn it on in Settings.")

  static let liveActivitiesOffMessage = String(
    localized:
      "iOS shows the alarm as a Live Activity. Turn Live Activities on for Ctrus in Settings, or the alarm won't come up on the lock screen."
  )

  /// Checked when an Alarm mode profile is saved, asking for alarm access if
  /// it hasn't been yet. Returns why the profile can't be saved, if it can't.
  @MainActor
  static func alarmSetupProblem(for draft: BlockedProfileDraft) async -> String? {
    guard draft.useAlarm else { return nil }
    guard #available(iOS 26.0, *), await AlarmScheduleUtil.requestAuthorization() else {
      return alarmAccessDeniedMessage
    }
    // Wakes the phone when iOS holds an alarm back; the alarm itself doesn't
    // need it, so a refusal doesn't stop the profile being saved.
    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [
      .alert, .sound,
    ])
    // Unlike alarm access, there's no asking for these: only Settings turns them on.
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      return liveActivitiesOffMessage
    }
    return nil
  }

  @Published private(set) var isRinging = false
  @Published private(set) var snoozedUntil: Date?
  @Published private(set) var dueProfileId: UUID?
  /// Set when the alarm opens the app, so that profile's card opens expanded.
  @Published var expandRequestProfileId: UUID?
  /// Set alongside it, so that card goes straight to scanning the Ctrus.
  @Published var stopRequestProfileId: UUID?
  @Published private(set) var now = Date()

  private struct AlarmRecord: Codable {
    /// When this alarm is due — kept while the spares move about for a
    /// snooze or the app being open.
    var alarmDate: Date
    var alarmIds: [UUID]
    // Optional so records from before these still decode, and get set
    // again with them.
    var allowsSnooze: Bool?
    var soundId: String?
    /// How many times this alarm has been snoozed.
    var snoozesUsed: Int?
  }

  private let defaults = UserDefaults.standard
  private let recordsKey = "wakeAlarmRecords"
  private let snoozedUntilKey = "wakeAlarmSnoozedUntil"
  private let sessionEndsKey = "wakeAlarmSessionEnds"

  private var player: AVAudioPlayer?
  private var previewPlayer: AVAudioPlayer?
  private var previewStop: DispatchWorkItem?
  private var vibrationTimer: Timer?
  private var hapticEngine: CHHapticEngine?
  private var hapticPlayer: CHHapticAdvancedPatternPlayer?
  private var tickTimer: Timer?
  private var lastSparesPush = Date.distantPast
  private var ringingSoundId: String?
  // The app's sound couldn't be heard, so the system alarm was set to ring.
  private var handedToSystem = false
  // So a sound that keeps failing to start is logged once, not every second.
  private var hasLoggedPlayFailure = false
  private let callObserver = CXCallObserver()
  private var leaveWatch: Task<Void, Never>?
  private var leaveWatchBackgroundTask = UIBackgroundTaskIdentifier.invalid
  // AlarmKit calls run one after another, so two refreshes can't both set an
  // alarm for the same profile and leave one of them behind.
  private var lastOperation: Task<Void, Never>?

  private init() {
    snoozedUntil = defaults.object(forKey: snoozedUntilKey) as? Date

    let center = NotificationCenter.default
    center.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.appBecameActive()
    }
    center.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.appEnteredBackground()
    }

    // Opened by the alarm, the app can already be active by the time this exists.
    if UIApplication.shared.applicationState == .active {
      appBecameActive()
    }
  }

  @discardableResult
  private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    let previous = lastOperation
    let task = Task { @MainActor in
      await previous?.value
      await operation()
    }
    lastOperation = task
    return task
  }

  // MARK: - Keeping the alarms in line with the profiles

  /// Sets, moves or cancels this profile's alarm to match its schedule and
  /// session. Safe to call any time.
  func refresh(profileId: UUID) {
    guard #available(iOS 26.0, *) else { return }
    enqueue { await self.refreshAlarm(for: profileId) }
  }

  func refreshAll() {
    guard #available(iOS 26.0, *) else { return }
    enqueue {
      var profileIds = Set(SharedData.profileSnapshots.keys.compactMap(UUID.init(uuidString:)))
      profileIds.formUnion(self.records.keys.compactMap(UUID.init(uuidString:)))
      for profileId in profileIds {
        await self.refreshAlarm(for: profileId)
      }
      self.removeStrayAlarms()
      self.updateDueState()
    }
  }

  /// Alarms no record knows about — left by an earlier version, or by a
  /// record that was replaced — would ring, or stay in the Dynamic Island,
  /// with nothing in the app to stop them.
  @available(iOS 26.0, *)
  @MainActor
  private func removeStrayAlarms() {
    let known = Set(records.values.flatMap(\.alarmIds))
    let strays = AlarmScheduleUtil.allAlarms.filter { !known.contains($0.id) }
    AlarmScheduleUtil.cancel(strays.map(\.id))
  }

  @available(iOS 26.0, *)
  @MainActor
  private func refreshAlarm(for profileId: UUID) async {
    let record = records[profileId.uuidString]
    let desiredDate = desiredAlarmDate(for: profileId)

    guard let desiredDate, let snapshot = SharedData.snapshot(for: profileId.uuidString) else {
      if let record {
        AlarmScheduleUtil.cancel(record.alarmIds)
        setRecord(nil, for: profileId)
      }
      return
    }

    // A change of sound or snooze settings sets the same alarm again, which
    // doesn't give back the snoozes it has used.
    let snoozesUsed = record?.alarmDate == desiredDate ? record?.snoozesUsed ?? 0 : 0
    let allowsSnooze = isSnoozeAvailable(in: snapshot, snoozesUsed: snoozesUsed)
    let soundId = snapshot.schedule?.alarmSoundId ?? BlockedProfileSchedule.defaultAlarmSound

    // Already set for this alarm; a due one is looked after by the ringing
    // and snooze below.
    if let record, record.alarmDate == desiredDate, record.allowsSnooze == allowsSnooze,
      record.soundId == soundId
    {
      // Unless AlarmKit no longer has any of them (a move of the spares that
      // failed, say): then nothing would ring, so they're set again.
      if !AlarmScheduleUtil.alarms(withIds: record.alarmIds).isEmpty {
        return
      }
      log.error("Alarms for \(profileId, privacy: .public) are gone; setting them again")
    }

    if let record {
      AlarmScheduleUtil.cancel(record.alarmIds)
    }

    // A running session's alarm can already be due. If the app is open to
    // ring it, the spares go a minute ahead, as tick() keeps them.
    let isDue = desiredDate <= Date()
    let lead =
      isDue && UIApplication.shared.applicationState == .active ? Self.inAppSparesLead : 1
    let ids = await AlarmScheduleUtil.schedule(
      at: max(desiredDate, Date().addingTimeInterval(lead)),
      profileId: profileId,
      profileName: snapshot.name,
      soundId: soundId,
      allowsSnooze: allowsSnooze
    )
    setRecord(
      AlarmRecord(
        alarmDate: desiredDate, alarmIds: ids, allowsSnooze: allowsSnooze, soundId: soundId,
        snoozesUsed: snoozesUsed),
      for: profileId)
  }

  /// The running session's alarm, or else the next session's.
  private func desiredAlarmDate(for profileId: UUID, now: Date = Date()) -> Date? {
    guard let snapshot = SharedData.snapshot(for: profileId.uuidString),
      Self.isAlarmProfile(snapshot.blockingStrategyId),
      let schedule = snapshot.schedule, schedule.isActive
    else {
      return nil
    }

    if let session = Self.runningSession, session.blockedProfileId == profileId {
      return schedule.alarmDate(after: session.startTime)
    }

    // An occurrence under way without a session gets one from the app, so
    // its alarm stays — unless its session already ran and was stopped.
    if let start = schedule.currentAlarmOccurrenceStart(
      now: now, grace: Self.missedSessionGrace, skip: snapshot.scheduleSkip),
      start > sessionEnds[profileId.uuidString] ?? .distantPast
    {
      return schedule.alarmDate(after: start)
    }

    // Otherwise the next occurrence's, leaving out one too close to the last
    // save for the Screen Time extension to start.
    var searchFrom = now
    while let start = schedule.nextStartDate(
      now: searchFrom, bufferSeconds: 0, skip: snapshot.scheduleSkip)
    {
      if schedule.isPastRegistrationSettleWindow(now: start) {
        return schedule.alarmDate(after: start)
      }
      searchFrom = start.addingTimeInterval(1)
    }
    return nil
  }

  // MARK: - The session's end

  /// The Ctrus or an emergency unblock ended the session: silence it and set
  /// the next session's alarm.
  func sessionEnded(profileId: UUID, at endDate: Date = Date()) {
    log.notice("Session ended for \(profileId, privacy: .public)")
    stopSound()
    setSnoozedUntil(nil)
    setDueProfileId(nil)
    setSessionEnd(endDate, for: profileId)

    guard #available(iOS 26.0, *) else { return }
    enqueue {
      if let record = self.records[profileId.uuidString] {
        AlarmScheduleUtil.cancel(record.alarmIds)
        self.setRecord(nil, for: profileId)
      }
      await self.refreshAlarm(for: profileId)
    }
  }

  // MARK: - Ringing

  /// Slid away on the alarm: the app opens on this profile.
  func alarmOpenedApp(profileId: String) {
    guard let profileId = UUID(uuidString: profileId) else { return }
    expandRequestProfileId = profileId
    stopRequestProfileId = profileId
    updateDueState()
    now = Date()

    // Rang without a session (it didn't start), so there's nothing to stop.
    if dueProfileId != profileId {
      refresh(profileId: profileId)
    }
  }

  func snooze() {
    guard let profileId = dueProfileId else { return }
    Task { await snooze(profileId: profileId) }
  }

  /// Also reached from the alarm's own Snooze button, with the app in the
  /// background, so it waits for the spares to have moved.
  @MainActor
  func snooze(profileId: UUID) async {
    // Checked against the clock: `now` stands still with the app in the background.
    let isAlreadySnoozed = snoozedUntil.map { $0 > Date() } ?? false
    guard !isAlreadySnoozed, canSnooze(profileId: profileId) else { return }

    let snoozeMinutes =
      SharedData.snapshot(for: profileId.uuidString)?.schedule?.alarmSnoozeMinutes
      ?? BlockedProfileSchedule.defaultSnoozeMinutes
    let until = Date().addingTimeInterval(TimeInterval(snoozeMinutes * 60))
    log.notice("Snoozed \(profileId, privacy: .public) until \(until, privacy: .public)")
    setSnoozedUntil(until)
    stopSound()

    if #available(iOS 26.0, *) {
      // Counted in the queue, so a move of the spares under way can't write
      // its older record over the count. The spares set here go without the
      // Snooze button if this was the last one.
      await enqueue {
        self.countSnooze(of: profileId)
        await self.moveSpares(of: profileId, to: until)
      }.value
    }
  }

  func canSnooze(profileId: UUID) -> Bool {
    guard let snapshot = SharedData.snapshot(for: profileId.uuidString) else { return false }
    return isSnoozeAvailable(
      in: snapshot, snoozesUsed: records[profileId.uuidString]?.snoozesUsed ?? 0)
  }

  private func isSnoozeAvailable(
    in snapshot: SharedData.ProfileSnapshot, snoozesUsed: Int
  ) -> Bool {
    guard snapshot.enableSnooze ?? true else { return false }
    return snapshot.schedule?.allowsSnooze(afterUsing: snoozesUsed) ?? true
  }

  private func countSnooze(of profileId: UUID) {
    guard var record = records[profileId.uuidString] else { return }
    record.snoozesUsed = (record.snoozesUsed ?? 0) + 1
    setRecord(record, for: profileId)
  }

  /// When the running session's alarm is due, kept while a snooze moves the
  /// spares about.
  func alarmDate(for profileId: UUID) -> Date? {
    records[profileId.uuidString]?.alarmDate
  }

  var isSnoozed: Bool {
    guard let snoozedUntil else { return false }
    return snoozedUntil > now
  }

  private var isOnCall: Bool {
    callObserver.calls.contains { !$0.hasEnded }
  }

  private func appBecameActive() {
    log.notice(
      "App became active; due: \(self.dueProfileId?.uuidString ?? "none", privacy: .public)")
    leaveWatch?.cancel()
    leaveWatch = nil
    endLeaveWatchBackgroundTask()
    refreshAll()
    startTicking()
  }

  private func appEnteredBackground() {
    tickTimer?.invalidate()
    tickTimer = nil
    // Only meant for the opening the alarm caused.
    stopRequestProfileId = nil

    guard let profileId = dueProfileId, !isSnoozed else { return }
    log.notice("App left while \(profileId, privacy: .public) is due; handing to the system alarm")
    stopSound()

    // The sound can't outlive the app, so the system alarm comes straight
    // back. Leaving to force-quit the app comes through here too.
    guard #available(iOS 26.0, *) else { return }
    leaveWatch?.cancel()
    endLeaveWatchBackgroundTask()
    leaveWatchBackgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
      self?.leaveWatch?.cancel()
      self?.endLeaveWatchBackgroundTask()
    }
    let ringAgainAt = Date().addingTimeInterval(isOnCall ? Self.callHold : Self.leaveHandOffDelay)
    enqueue { await self.moveSpares(of: profileId, to: ringAgainAt) }

    // Left to make a call: once it starts, the alarm stops ringing over it.
    leaveWatch = Task { @MainActor in
      let watchUntil = Date().addingTimeInterval(Self.leaveCallWatch)
      while !Task.isCancelled, Date() < watchUntil {
        if self.isOnCall {
          log.notice("Call started after leaving; holding the alarm")
          let holdUntil = Date().addingTimeInterval(Self.callHold)
          await self.enqueue { await self.moveSpares(of: profileId, to: holdUntil) }.value
          break
        }
        try? await Task.sleep(for: .seconds(1))
      }
      self.endLeaveWatchBackgroundTask()
    }
  }

  private func endLeaveWatchBackgroundTask() {
    guard leaveWatchBackgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(leaveWatchBackgroundTask)
    leaveWatchBackgroundTask = .invalid
  }

  private func startTicking() {
    tickTimer?.invalidate()
    tick()
    tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      self?.tick()
    }
  }

  private func tick() {
    let currentDate = Date()
    // Only the snooze countdown shows the time, so the cards aren't redrawn
    // every second for nothing.
    if snoozedUntil != nil {
      now = currentDate
    }
    updateDueState()

    guard let profileId = dueProfileId else {
      stopSound()
      return
    }

    // Ends a second early so the app takes over before the system alarm set
    // for the end of the snooze goes off.
    if let snoozedUntil, snoozedUntil.timeIntervalSince(currentDate) > 1 {
      return
    }
    if snoozedUntil != nil {
      setSnoozedUntil(nil)
    }

    guard #available(iOS 26.0, *) else {
      if !isRinging { startSound(for: profileId) }
      return
    }

    // Quiet during a call; it rings again once the call is over.
    if isOnCall {
      stopSound()
      if currentDate.timeIntervalSince(lastSparesPush) >= 30 {
        lastSparesPush = currentDate
        log.notice("On a call; holding the alarm")
        let holdUntil = currentDate.addingTimeInterval(Self.callHold)
        enqueue { await self.moveSpares(of: profileId, to: holdUntil) }
      }
      return
    }

    // Another sound (music from Control Center, say) cuts it off; it's
    // started again rather than left silent.
    if !isRinging || !isSoundPlaying {
      stopSound()
      startSound(for: profileId)
    }

    // While it can be heard in the app the system alarms are kept a minute
    // ahead, so they only ring once the app is gone. If it can't — cut off
    // or turned down — they ring now.
    let isAudible =
      isSoundPlaying
      && (ringingSoundId == BlockedProfileSchedule.vibrateAlarmSound
        || AVAudioSession.sharedInstance().outputVolume >= Self.minimumInAppVolume)
    if isAudible {
      if handedToSystem {
        log.notice("In-app sound audible again")
      }
      handedToSystem = false
      if currentDate.timeIntervalSince(lastSparesPush) >= 30 {
        lastSparesPush = currentDate
        let sparesAt = currentDate.addingTimeInterval(Self.inAppSparesLead)
        enqueue { await self.moveSpares(of: profileId, to: sparesAt) }
      }
    } else if !handedToSystem {
      handedToSystem = true
      lastSparesPush = .distantPast
      // One already ringing is left to ring: moving the spares would stop it
      // for one that has yet to start.
      let isSystemRinging = AlarmScheduleUtil.alarms(
        withIds: records[profileId.uuidString]?.alarmIds ?? []
      ).contains { $0.state == .alerting }
      log.notice(
        "In-app sound can't be heard; system alarm already ringing: \(isSystemRinging, privacy: .public)"
      )
      if !isSystemRinging {
        let ringAt = currentDate.addingTimeInterval(1)
        enqueue { await self.moveSpares(of: profileId, to: ringAt) }
      }
    }
  }

  private var isSoundPlaying: Bool {
    guard isRinging else { return false }
    return ringingSoundId == BlockedProfileSchedule.vibrateAlarmSound || player?.isPlaying == true
  }

  private func updateDueState() {
    guard let session = Self.runningSession,
      let record = records[session.blockedProfileId.uuidString],
      record.alarmDate <= Date()
    else {
      setDueProfileId(nil)
      return
    }
    setDueProfileId(session.blockedProfileId)
  }

  private func setDueProfileId(_ profileId: UUID?) {
    guard dueProfileId != profileId else { return }
    log.notice("Due profile: \(profileId?.uuidString ?? "none", privacy: .public)")
    dueProfileId = profileId
  }

  @available(iOS 26.0, *)
  @MainActor
  private func moveSpares(of profileId: UUID, to date: Date) async {
    guard var record = records[profileId.uuidString],
      let snapshot = SharedData.snapshot(for: profileId.uuidString)
    else {
      return
    }

    let allowsSnooze = isSnoozeAvailable(in: snapshot, snoozesUsed: record.snoozesUsed ?? 0)
    let soundId = snapshot.schedule?.alarmSoundId ?? BlockedProfileSchedule.defaultAlarmSound
    log.notice("Moving spares of \(profileId, privacy: .public) to \(date, privacy: .public)")
    let newIds = await AlarmScheduleUtil.schedule(
      at: date,
      profileId: profileId,
      profileName: snapshot.name,
      soundId: soundId,
      allowsSnooze: allowsSnooze
    )
    // The old ones go only once new ones are set, so a move that fails leaves
    // the alarm where it was rather than nowhere.
    guard !newIds.isEmpty else {
      log.error("Couldn't move spares of \(profileId, privacy: .public); keeping the old ones")
      return
    }
    AlarmScheduleUtil.cancel(record.alarmIds)
    record.alarmIds = newIds
    record.allowsSnooze = allowsSnooze
    record.soundId = soundId
    setRecord(record, for: profileId)
  }

  // MARK: - Sound

  private func startSound(for profileId: UUID) {
    let soundId =
      SharedData.snapshot(for: profileId.uuidString)?.schedule?.alarmSoundId
      ?? BlockedProfileSchedule.defaultAlarmSound

    do {
      try AVAudioSession.sharedInstance().setCategory(.playback)
      try AVAudioSession.sharedInstance().setActive(true)
    } catch {
      log.error("Couldn't start the audio session: \(error, privacy: .public)")
    }

    isRinging = true
    ringingSoundId = soundId
    lastSparesPush = .distantPast

    // The system alarm vibrates alongside its sound, so the app does too.
    startVibration()

    guard soundId != BlockedProfileSchedule.vibrateAlarmSound else { return }

    player = makePlayer(for: soundId)
    player?.numberOfLoops = -1
    let isPlaying = player?.play() ?? false
    if isPlaying {
      if hasLoggedPlayFailure {
        log.notice("In-app sound started")
      }
      hasLoggedPlayFailure = false
    } else if !hasLoggedPlayFailure {
      hasLoggedPlayFailure = true
      log.error(
        "In-app sound \(soundId, privacy: .public) didn't start (player: \(self.player != nil, privacy: .public))"
      )
    }
  }

  private func stopSound() {
    player?.stop()
    player = nil
    stopVibration()
    ringingSoundId = nil

    guard isRinging else { return }
    isRinging = false
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  // MARK: - Vibration

  /// iOS's own "Alert" vibration, which the system alarm falls back to for a
  /// tone of its own like Ctrus's: a second at full strength, then still
  /// until two seconds have gone by, over and over.
  private static let vibrationOn: TimeInterval = 1
  private static let vibrationPeriod: TimeInterval = 2

  private func startVibration() {
    stopVibration()
    guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
      startFallbackVibration()
      return
    }

    do {
      let engine = try CHHapticEngine()
      engine.playsHapticsOnly = true
      engine.isAutoShutdownEnabled = false
      // Reset when the system takes the haptics away (another app's audio,
      // say); brought back so the alarm doesn't go still.
      engine.resetHandler = { [weak self] in
        DispatchQueue.main.async {
          guard let self, self.isRinging else { return }
          log.notice("Haptic engine reset; starting the vibration again")
          self.startVibration()
        }
      }
      try engine.start()

      let buzz = CHHapticEvent(
        eventType: .hapticContinuous,
        parameters: [
          CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
          CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.6),
        ],
        relativeTime: 0,
        duration: Self.vibrationOn
      )
      let pattern = try CHHapticPattern(events: [buzz], parameters: [])
      let player = try engine.makeAdvancedPlayer(with: pattern)
      player.loopEnabled = true
      player.loopEnd = Self.vibrationPeriod
      try player.start(atTime: CHHapticTimeImmediate)

      hapticEngine = engine
      hapticPlayer = player
    } catch {
      log.error("Couldn't start the alarm vibration: \(error, privacy: .public)")
      startFallbackVibration()
    }
  }

  /// The plain system buzz, for when Core Haptics can't be used.
  private func startFallbackVibration() {
    vibrationTimer = Timer.scheduledTimer(
      withTimeInterval: Self.vibrationPeriod, repeats: true
    ) { _ in
      AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    }
    AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
  }

  private func stopVibration() {
    vibrationTimer?.invalidate()
    vibrationTimer = nil
    try? hapticPlayer?.stop(atTime: CHHapticTimeImmediate)
    hapticPlayer = nil
    hapticEngine?.resetHandler = {}
    hapticEngine?.stop()
    hapticEngine = nil
  }

  /// Plays a sound for 3 seconds while choosing it.
  func previewSound(_ soundId: String) {
    guard !isRinging else { return }

    if soundId == BlockedProfileSchedule.vibrateAlarmSound {
      AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
      return
    }

    try? AVAudioSession.sharedInstance().setCategory(.playback)
    try? AVAudioSession.sharedInstance().setActive(true)
    previewPlayer?.stop()
    previewPlayer = makePlayer(for: soundId)
    previewPlayer?.numberOfLoops = -1
    previewPlayer?.prepareToPlay()
    previewPlayer?.play()

    // Replaced on every pick, so an earlier pick's stop can't cut this one
    // short — or stop it before it's heard at all.
    previewStop?.cancel()
    let stop = DispatchWorkItem { [weak self] in
      self?.previewPlayer?.stop()
      self?.previewPlayer = nil
    }
    previewStop = stop
    DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: stop)
  }

  private func makePlayer(for soundId: String) -> AVAudioPlayer? {
    guard let url = Bundle.main.url(forResource: soundId, withExtension: "caf") else {
      return nil
    }
    return try? AVAudioPlayer(contentsOf: url)
  }

  // MARK: - Storage

  private var records: [String: AlarmRecord] {
    guard let data = defaults.data(forKey: recordsKey) else { return [:] }
    return (try? JSONDecoder().decode([String: AlarmRecord].self, from: data)) ?? [:]
  }

  private func setRecord(_ record: AlarmRecord?, for profileId: UUID) {
    var all = records
    all[profileId.uuidString] = record
    if let data = try? JSONEncoder().encode(all) {
      defaults.set(data, forKey: recordsKey)
    }
  }

  /// When this profile's last session was stopped, however it was stopped.
  func lastSessionEnd(for profileId: UUID) -> Date? {
    sessionEnds[profileId.uuidString]
  }

  private var sessionEnds: [String: Date] {
    defaults.dictionary(forKey: sessionEndsKey) as? [String: Date] ?? [:]
  }

  private func setSessionEnd(_ date: Date, for profileId: UUID) {
    var all = sessionEnds
    all[profileId.uuidString] = date
    defaults.set(all, forKey: sessionEndsKey)
  }

  private func setSnoozedUntil(_ date: Date?) {
    now = Date()
    snoozedUntil = date
    defaults.set(date, forKey: snoozedUntilKey)
  }
}
