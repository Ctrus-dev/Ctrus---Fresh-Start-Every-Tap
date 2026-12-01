import SwiftData
import SwiftUI
import WidgetKit

class StrategyManager: ObservableObject {
  static var shared = StrategyManager()

  // Full set of strategies the app knows how to run, including ones no longer
  // offered in the picker but still needed to resolve existing profiles and
  // internal flows (Emergency Unblock, deep link/background stop, Shortcuts).
  static let availableStrategies: [BlockingStrategy] = [
    NFCSoftUnblockBlockingStrategy(),
    ManualBlockingStrategy(),
    NFCBlockingStrategy(),
    NFCManualBlockingStrategy(),
    NFCTimerBlockingStrategy(),
    NFCPauseTimerBlockingStrategy(),
    ShortcutTimerBlockingStrategy(),
    ScheduleBlockingStrategy(),
    AlarmBlockingStrategy(),
  ]

  // Strategies that only ever start on their own, at the schedule's time.
  static let scheduledStrategyIds: Set<String> = [
    ScheduleBlockingStrategy.id,
    AlarmBlockingStrategy.id,
  ]

  // The only strategies whose sessions already end with a Ctrus, which child
  // mode then narrows down to the parents' (or an allowed child's) one.
  static let childModeStrategyIds: Set<String> = [
    NFCBlockingStrategy.id,
    NFCManualBlockingStrategy.id,
    ScheduleBlockingStrategy.id,
  ]

  // Strategies offered when creating or editing a profile.
  static let pickerStrategies: [BlockingStrategy] = [
    NFCBlockingStrategy(),
    NFCManualBlockingStrategy(),
  ]

  @Published var elapsedTime: TimeInterval = 0
  @Published var sessionDisplayTime: TimeInterval = 0
  @Published var timer: Timer?
  @Published var activeSession: BlockedProfileSession?

  @Published var showCustomStrategyView: Bool = false
  @Published var customStrategyView: (any View)? = nil
  @Published var customStrategyViewPresentationDetents: Set<PresentationDetent> = [
    .medium, .large,
  ]

  @Published var errorMessage: String?

  @AppStorage("emergencyUnblocksRemaining") private var emergencyUnblocksRemaining: Int = 3
  // Real time counted towards the current cycle by TrustedClock — the
  // phone's date can be moved forward, so it isn't used to tell when the
  // unblocks come back.
  @AppStorage("emergencyCycleElapsed") private var emergencyCycleElapsed: Double = 0

  @AppStorage("recoveryUnlocksRemaining") private var recoveryUnlocksRemaining: Int = 2
  @AppStorage("recoveryUnlocksResetPeriodInWeeks") private
    var recoveryUnlocksResetPeriodInWeeks: Int = 4
  // Same as the emergency cycle: real time counted by TrustedClock rather
  // than the phone's date, but only from the first unlock of the cycle.
  @AppStorage("recoveryCycleElapsed") private var recoveryCycleElapsed: Double = 0
  @AppStorage("isRecoveryCycleRunning") private var isRecoveryCycleRunning = false

  // A break's end is set on the phone's date, so moving it back would make
  // the break longer; the real time it has run is counted here instead.
  @AppStorage("breakRealElapsed") private var breakRealElapsed: Double = 0
  @AppStorage("breakRealAllowance") private var breakRealAllowance: Double = 0
  // The same for a pause, set when it's scheduled (DeviceActivityCenterUtil).
  @AppStorage("pauseRealElapsed") private var pauseRealElapsed: Double = 0
  @AppStorage("pauseRealAllowance") private var pauseRealAllowance: Double = 0

  // Drives the how-to caption under the profile list on Home — dismissed
  // for good the first time a session actually ends, however it ends
  // (Stop, Emergency, or a recovery code), since `handleSessionEnded` below
  // is the one place all of those paths funnel through.
  @AppStorage("hasCompletedFirstSession") private var hasCompletedFirstSession = false

  private let timersUtil = TimersUtil()
  private let appBlocker = AppBlockerUtil()

  var isBlocking: Bool {
    return activeSession?.isActive == true
  }

  var isBreakActive: Bool {
    return activeSession?.isBreakActive == true
  }

  var isBreakAvailable: Bool {
    return activeSession?.isBreakAvailable ?? false
  }

  var isPauseActive: Bool {
    return activeSession?.isPauseActive == true
  }

  func defaultReminderMessage(forProfile profile: BlockedProfiles?) -> String {
    guard let profile else {
      return String(localized: "Get back to productivity")
    }
    return String(localized: "Get back to productivity by enabling \(profile.name)")
  }

  func loadActiveSession(context: ModelContext) {
    activeSession = getActiveSession(context: context)

    if activeSession?.isActive == true {
      endBreakIfRealTimeIsUp()
      endPauseIfRealTimeIsUp()
      startTimer()
    } else {
      stopTimer()
      elapsedTime = 0
      sessionDisplayTime = 0
    }

    // Reload widget to reflect any changes from extension (e.g., timer expiration)
    WidgetCenter.shared.reloadTimelines(ofKind: "ProfileControlWidget")
  }

  func toggleBlocking(context: ModelContext, activeProfile: BlockedProfiles?) {
    if isBlocking {
      stopBlocking(context: context)
    } else {
      startBlocking(context: context, activeProfile: activeProfile)
    }
  }

  func toggleBreak(context: ModelContext) {
    guard let session = activeSession else {
      print("active session does not exist")
      return
    }

    if session.isBreakActive {
      stopBreak(context: context)
    } else {
      startBreak(context: context)
    }
  }

  func startTimer() {
    stopTimer()
    updateSessionTimes()

    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      self?.endBreakIfRealTimeIsUp()
      self?.endPauseIfRealTimeIsUp()
      self?.updateSessionTimes()
    }
  }

  func stopTimer() {
    timer?.invalidate()
    timer = nil
  }

  private func updateSessionTimes(at date: Date = Date()) {
    guard let session = activeSession else {
      elapsedTime = 0
      sessionDisplayTime = 0
      return
    }

    let focusTime = SessionTimeCalculator.elapsedFocusTime(for: session, at: date)
    elapsedTime = focusTime
    sessionDisplayTime = SessionTimeCalculator.displayedTime(
      for: session,
      elapsedFocusTime: focusTime,
      at: date
    )
  }

  // Opening a `ctrus.pt/profile/<id>` universal link can reach this app
  // with zero user confirmation (a link tapped in Messages/Safari/anywhere).
  // Starting a session from that is harmless, but silently *stopping* one
  // defeats the whole point of a self-control app, so resolving what a link
  // would do is split from actually doing it — callers can confirm a stop
  // before calling `performDeepLinkAction`.
  enum DeepLinkSessionAction {
    case start(profile: BlockedProfiles)
    case stop(activeSession: BlockedProfileSession, thenStart: BlockedProfiles?)
    case blockedByDisableBackgroundStops(profileName: String)
    case profileNotFound
    case invalidLink
  }

  func resolveDeepLinkAction(_ profileId: String, context: ModelContext) -> DeepLinkSessionAction {
    guard let profileUUID = UUID(uuidString: profileId) else {
      return .invalidLink
    }

    guard
      let profile = try? BlockedProfiles.findProfile(byID: profileUUID, in: context)
    else {
      return .profileNotFound
    }

    guard let localActiveSession = getActiveSession(context: context) else {
      return .start(profile: profile)
    }

    if localActiveSession.blockedProfile.blocksBackgroundStops {
      return .blockedByDisableBackgroundStops(profileName: localActiveSession.blockedProfile.name)
    }

    let thenStart = localActiveSession.blockedProfile.id != profile.id ? profile : nil
    return .stop(activeSession: localActiveSession, thenStart: thenStart)
  }

  func performDeepLinkAction(_ action: DeepLinkSessionAction, context: ModelContext) {
    let manualStrategy = getStrategy(id: ManualBlockingStrategy.id, context: context)

    switch action {
    case .start(let profile):
      _ = manualStrategy.startBlocking(context: context, profile: profile, forceStart: true)

    case .stop(let activeSession, let thenStart):
      _ = manualStrategy.stopBlocking(context: context, session: activeSession)

      if let thenStart {
        print("User is switching sessions from deep link")
        _ = manualStrategy.startBlocking(context: context, profile: thenStart, forceStart: true)
      }

    case .blockedByDisableBackgroundStops(let profileName):
      print("profile: \(profileName) has disable background stops enabled, not stopping it")
      self.errorMessage =
        String(
          localized:
            "Profile \(profileName) has disable background stops enabled, not stopping it"
        )

    case .profileNotFound:
      self.errorMessage =
        String(localized: "Failed to find a profile stored locally that matches the tag")

    case .invalidLink:
      self.errorMessage = String(localized: "Failed to parse profile in tag")
    }
  }

  func startSessionFromBackground(
    _ profileId: UUID,
    context: ModelContext,
    durationInMinutes: Int? = nil
  ) {
    do {
      guard
        let profile = try BlockedProfiles.findProfile(
          byID: profileId,
          in: context
        )
      else {
        self.errorMessage =
          String(localized: "Failed to find a profile stored locally that matches the tag")
        return
      }

      if let localActiveSession = getActiveSession(context: context) {
        print(
          "session is already active for profile: \(localActiveSession.blockedProfile.name), not starting a new one"
        )
        return
      }

      if let duration = durationInMinutes {
        if duration < 15 || duration > 1440 {
          self.errorMessage = String(localized: "Duration must be between 15 and 1440 minutes")
          return
        }

        if let strategyTimerData = StrategyTimerData.toData(
          from: StrategyTimerData(durationInMinutes: duration, hideStopButton: false)
        ) {
          profile.strategyData = strategyTimerData
          profile.updatedAt = Date()
          BlockedProfiles.updateSnapshot(for: profile)
          try context.save()
        }

        let shortcutTimerStrategy = getStrategy(
          id: ShortcutTimerBlockingStrategy.id, context: context)
        _ = shortcutTimerStrategy.startBlocking(
          context: context,
          profile: profile,
          forceStart: true
        )
      } else {
        let manualStrategy = getStrategy(id: ManualBlockingStrategy.id, context: context)
        _ = manualStrategy.startBlocking(
          context: context,
          profile: profile,
          forceStart: true
        )
      }
    } catch {
      self.errorMessage = String(localized: "Something went wrong fetching profile")
    }
  }

  func pauseActiveSessionFromBackground(
    context: ModelContext,
    schedulePause: (BlockedProfiles) throws -> Void =
      DeviceActivityCenterUtil.schedulePauseTimerActivity
  ) throws -> String {
    guard let session = getActiveSession(context: context) else {
      throw PauseActiveSessionError.noActiveSession
    }

    let profile = session.blockedProfile
    let profileName = profile.name
    let strategy = StrategyManager.availableStrategies.first {
      $0.getIdentifier() == session.tag
    }

    guard strategy?.hasPauseMode == true else {
      throw PauseActiveSessionError.unsupportedStrategy(profileName: profileName)
    }

    guard !session.isPauseActive else {
      throw PauseActiveSessionError.alreadyPaused(profileName: profileName)
    }

    guard !session.isBreakActive else {
      throw PauseActiveSessionError.breakActive(profileName: profileName)
    }

    do {
      try schedulePause(profile)
    } catch {
      throw PauseActiveSessionError.schedulingFailed(
        profileName: profileName,
        reason: error.localizedDescription
      )
    }

    return profileName
  }

  func stopSessionFromBackground(
    _ profileId: UUID,
    context: ModelContext
  ) {
    do {
      guard
        let profile = try BlockedProfiles.findProfile(
          byID: profileId,
          in: context
        )
      else {
        self.errorMessage =
          String(localized: "Failed to find a profile stored locally that matches the tag")
        return
      }

      let manualStrategy = getStrategy(id: ManualBlockingStrategy.id, context: context)

      guard let localActiveSession = getActiveSession(context: context) else {
        print(
          "session is not active for profile: \(profile.name), not stopping it"
        )
        return
      }

      if localActiveSession.blockedProfile.id != profile.id {
        print(
          "session is not active for profile: \(profile.name), not stopping it"
        )
        self.errorMessage =
          String(localized: "Session is not active for profile: \(profile.name), not stopping it")
        return
      }

      if profile.blocksBackgroundStops {
        print(
          "profile: \(profile.name) has disable background stops enabled, not stopping it"
        )
        self.errorMessage =
          String(
            localized:
              "Profile \(profile.name) has disable background stops enabled, not stopping it"
          )
        return
      }

      let _ = manualStrategy.stopBlocking(
        context: context,
        session: localActiveSession
      )
    } catch {
      self.errorMessage = String(localized: "Something went wrong fetching profile")
    }
  }

  func getRemainingEmergencyUnblocks() -> Int {
    return emergencyUnblocksRemaining
  }

  func emergencyUnblock(context: ModelContext) {
    // Do not allow emergency unblocks if there are no remaining
    if emergencyUnblocksRemaining == 0 {
      return
    }

    // Do not allow emergency unblocks if there is no active session
    guard let activeSession = getActiveSession(context: context) else {
      return
    }

    // Enforce the profile's own setting here too, not just in the UI that
    // decides whether to show the button — any future caller of this
    // function must not be able to bypass a profile that disabled it.
    guard activeSession.blockedProfile.enableEmergencyUnblock else {
      return
    }

    // Stop the active session using the manual strategy, by passes any other strategy in view
    let manualStrategy = getStrategy(id: ManualBlockingStrategy.id, context: context)
    _ = manualStrategy.stopBlocking(
      context: context,
      session: activeSession
    )

    // Do end sections for the profile
    self.scheduleReminder(profile: activeSession.blockedProfile)
    self.stopTimer()

    // Decrement the remaining emergency unblocks
    emergencyUnblocksRemaining -= 1

    // Refresh widgets when emergency unblock ends session
    WidgetCenter.shared.reloadTimelines(ofKind: "ProfileControlWidget")
  }

  /// Ends the active session once the parents have confirmed it (their
  /// Ctrus or their code), without using an emergency unblock.
  func endSessionConfirmedByParents(context: ModelContext) {
    guard let activeSession = getActiveSession(context: context) else { return }

    let manualStrategy = getStrategy(id: ManualBlockingStrategy.id, context: context)
    _ = manualStrategy.stopBlocking(context: context, session: activeSession)
  }

  func resetEmergencyUnblocks() {
    emergencyUnblocksRemaining = 3
    emergencyCycleElapsed = 0
  }

  func checkAndResetEmergencyUnblocks() {
    emergencyCycleElapsed += TrustedClock.emergencyCycle.trustedElapsed()

    if emergencyCycleElapsed >= emergencyCyclePeriodInSeconds {
      emergencyUnblocksRemaining = 3
      emergencyCycleElapsed = 0
    }
  }

  func getNextResetDate() -> Date? {
    let remainingTime = max(0, emergencyCyclePeriodInSeconds - emergencyCycleElapsed)
    return Date().addingTimeInterval(remainingTime)
  }

  private var emergencyCyclePeriodInSeconds: TimeInterval {
    TimeInterval(getResetPeriodInWeeks() * 7 * 24 * 60 * 60)
  }

  func getResetPeriodInWeeks() -> Int {
    return 4
  }

  func getRemainingRecoveryUnlocks() -> Int {
    return recoveryUnlocksRemaining
  }

  func checkAndResetRecoveryUnlocks() {
    // Read every time, even with no cycle running, so a cycle that starts
    // later only counts time from its own start.
    let elapsed = TrustedClock.recoveryCycle.trustedElapsed()

    // No cooldown until the recovery unlock has actually been used once
    guard isRecoveryCycleRunning else {
      return
    }

    recoveryCycleElapsed += elapsed

    if recoveryCycleElapsed >= recoveryCyclePeriodInSeconds {
      resetRecoveryUnlocks()
    }
  }

  func resetRecoveryUnlocks() {
    recoveryUnlocksRemaining = 2
    recoveryCycleElapsed = 0
    isRecoveryCycleRunning = false
  }

  func getNextRecoveryResetDate() -> Date? {
    // Available as soon as the first unlock is used, not just once they're
    // all gone — the "1 left" message shows this too, not only "0 left".
    guard isRecoveryCycleRunning else {
      return nil
    }

    let remainingTime = max(0, recoveryCyclePeriodInSeconds - recoveryCycleElapsed)
    return Date().addingTimeInterval(remainingTime)
  }

  private var recoveryCyclePeriodInSeconds: TimeInterval {
    TimeInterval(recoveryUnlocksResetPeriodInWeeks * 7 * 24 * 60 * 60)
  }

  static func getStrategyFromId(id: String) -> BlockingStrategy {
    if let strategy = availableStrategies.first(
      where: {
        $0.getIdentifier() == id
      })
    {
      return strategy
    } else {
      return NFCBlockingStrategy()
    }
  }

  private func getStrategy(id: String, context: ModelContext) -> BlockingStrategy {
    var strategy = StrategyManager.getStrategyFromId(id: id)

    strategy.onSessionCreation = { session in
      switch session {
      case .paused:
        self.handlePauseStarted(context: context)
      case .started(let session):
        self.handleSessionStarted(session: session)
      case .ended(let endedProfile):
        self.handleSessionEnded(profile: endedProfile)
      }
    }

    strategy.onErrorMessage = { message in
      self.dismissView()

      self.errorMessage = message
    }

    return strategy
  }

  private func startBreak(context: ModelContext) {
    guard let session = activeSession else {
      print("Breaks only available in active session")
      return
    }

    if !session.isBreakAvailable {
      print("Breaks is not availble")
      return
    }

    let remainingBreakAllowance = session.remainingBreakAllowance()
    guard remainingBreakAllowance > 0 else {
      print("No break allowance remaining")
      return
    }

    session.startBreak()
    _ = TrustedClock.breakTime.trustedElapsed()
    breakRealElapsed = 0
    breakRealAllowance = remainingBreakAllowance
    appBlocker.deactivateRestrictionsForBreak(
      for: BlockedProfiles.getSnapshot(for: session.blockedProfile))
    try? context.save()

    // Start the break timer activity
    DeviceActivityCenterUtil.startBreakTimerActivity(
      for: session.blockedProfile,
      durationInSeconds: remainingBreakAllowance
    )

    // Schedule a reminder to get back to the profile after the break
    scheduleBreakReminder(
      profile: session.blockedProfile,
      durationInSeconds: remainingBreakAllowance
    )

    // Refresh widgets when break starts
    WidgetCenter.shared.reloadTimelines(ofKind: "ProfileControlWidget")

    updateSessionTimes()
  }

  private func stopBreak(context: ModelContext) {
    guard let session = activeSession else {
      print("Breaks only available in active session")
      return
    }

    if !session.isBreakActive {
      print("Breaks is not availble")
      return
    }

    session.endBreak()
    breakRealAllowance = 0
    appBlocker.activateRestrictions(for: BlockedProfiles.getSnapshot(for: session.blockedProfile))
    try? context.save()

    // Remove the break timer activity
    DeviceActivityCenterUtil.removeBreakTimerActivity(for: session.blockedProfile)

    // Only the break's own reminder — wiping every pending notification here
    // also took out the repeating "starts in 5 minutes" schedule reminders.
    timersUtil.cancelNotification(identifier: breakReminderIdentifier(for: session.blockedProfile))

    // Refresh widgets when break ends
    WidgetCenter.shared.reloadTimelines(ofKind: "ProfileControlWidget")

    updateSessionTimes()
  }

  private func handlePauseStarted(context: ModelContext) {
    self.dismissView()

    // load the active session since the pause start time was set in a different thread
    loadActiveSession(context: context)

    // Refresh widgets when pause starts
    WidgetCenter.shared.reloadTimelines(ofKind: "ProfileControlWidget")
  }

  private func handleSessionStarted(session: BlockedProfileSession) {
    self.dismissView()
    self.checkAndResetEmergencyUnblocks()
    self.checkAndResetRecoveryUnlocks()

    if SoftUnblockGrantStore.activeSession?.sessionId != session.id {
      SoftUnblockGrantScheduler.stopAll()
      SoftUnblockGrantStore.clearAll()
    }

    // Remove any timers and notifications that were scheduled
    self.timersUtil.cancelAll()
    // Update the snapshot of the profile in case some settings were changed
    BlockedProfiles.updateSnapshot(for: session.blockedProfile)

    self.errorMessage = nil

    self.activeSession = session
    self.startTimer()

    // Refresh widgets when session starts
    WidgetCenter.shared.reloadTimelines(ofKind: "ProfileControlWidget")
  }

  private func handleSessionEnded(profile: BlockedProfiles) {
    self.hasCompletedFirstSession = true

    if WakeAlarmManager.isAlarmProfile(profile.blockingStrategyId) {
      WakeAlarmManager.shared.sessionEnded(profileId: profile.id)

      // Deferred so whatever is still showing the profile lets go of it first.
      if profile.isOneTimeAlarm, let context = profile.modelContext {
        DispatchQueue.main.async {
          try? BlockedProfiles.deleteProfile(profile, in: context)
          try? context.save()
        }
      }
    }
    self.dismissView()
    self.checkAndResetEmergencyUnblocks()
    self.checkAndResetRecoveryUnlocks()

    SoftUnblockGrantScheduler.stopAll()
    SoftUnblockGrantStore.clearAll()

    // Remove any timers and notifications that were scheduled
    self.timersUtil.cancelAll()
    self.activeSession = nil
    self.scheduleReminder(profile: profile)

    self.stopTimer()
    self.elapsedTime = 0
    self.sessionDisplayTime = 0

    // Refresh widgets when session ends
    WidgetCenter.shared.reloadTimelines(ofKind: "ProfileControlWidget")

    // Remove all break timer activities
    DeviceActivityCenterUtil.removeAllBreakTimerActivities()

    // Remove all strategy timer activities
    DeviceActivityCenterUtil.removeAllStrategyTimerActivities()

    // Remove all pause timer activities
    DeviceActivityCenterUtil.removeAllPauseTimerActivities()
  }

  private func dismissView() {
    showCustomStrategyView = false
    customStrategyView = nil
    customStrategyViewPresentationDetents = [.medium, .large]
  }

  private func presentCustomStrategyView(
    _ view: any View,
    presentationDetents: Set<PresentationDetent>
  ) {
    customStrategyView = view
    customStrategyViewPresentationDetents = presentationDetents
    showCustomStrategyView = true
  }

  private func getActiveSession(context: ModelContext)
    -> BlockedProfileSession?
  {
    // Before fetching the active session, sync any schedule sessions
    syncScheduleSessions(context: context)

    return
      BlockedProfileSession
      .mostRecentActiveSession(in: context)
  }

  private func syncScheduleSessions(context: ModelContext) {
    // Process any active scheduled sessions
    if let activeScheduledSession = SharedData.getActiveSharedSession() {
      BlockedProfileSession.upsertSessionFromSnapshot(
        in: context,
        withSnapshot: activeScheduledSession
      )
    }

    // Process any completed scheduled sessions
    let completedScheduleSessions = SharedData.getCompletedSessionsForSchedular()

    // A session that ended on its own while the app was closed (a schedule's
    // fixed duration, child mode's limit) never reaches handleSessionEnded,
    // but it still counts as having been through a whole session.
    if !completedScheduleSessions.isEmpty {
      hasCompletedFirstSession = true
    }

    for completedScheduleSession in completedScheduleSessions {
      BlockedProfileSession.upsertSessionFromSnapshot(
        in: context,
        withSnapshot: completedScheduleSession
      )
    }

    // Flush completed scheduled sessions
    SharedData.flushCompletedSessionsForSchedular()

    startMissedAlarmSession(context: context)
  }

  // The Screen Time extension can start a session late or not at all. Alarm
  // mode's alarm is set regardless, so without a session here it would ring
  // and then stop as soon as the app was opened, Ctrus or not.
  private func startMissedAlarmSession(context: ModelContext) {
    guard SharedData.getActiveSharedSession() == nil,
      BlockedProfileSession.mostRecentActiveSession(in: context) == nil,
      SharedData.lastKnownAuthorizationApproved,
      let profiles = try? context.fetch(FetchDescriptor<BlockedProfiles>())
    else {
      return
    }

    for profile in profiles where WakeAlarmManager.isAlarmProfile(profile.blockingStrategyId) {
      guard
        let start = profile.schedule?.currentAlarmOccurrenceStart(
          grace: WakeAlarmManager.missedSessionGrace, skip: profile.scheduleSkip),
        // Already ran, and was stopped.
        !profile.sessions.contains(where: {
          $0.startTime
            >= start.addingTimeInterval(-BlockedProfileSchedule.registrationSettleSeconds)
        }),
        let profileSnapshot = SharedData.snapshot(for: profile.id.uuidString)
      else {
        continue
      }

      // Started from the occurrence's start, so its alarm stays where it was.
      let sessionSnapshot = SharedData.SessionSnapshot(
        id: UUID().uuidString,
        tag: profile.id.uuidString,
        blockedProfileId: profile.id,
        startTime: start,
        forceStarted: true
      )
      SharedData.createActiveSharedSession(for: sessionSnapshot)
      AppBlockerUtil().activateRestrictions(for: profileSnapshot)
      BlockedProfileSession.upsertSessionFromSnapshot(in: context, withSnapshot: sessionSnapshot)
      WakeAlarmManager.shared.refresh(profileId: profile.id)
      return
    }
  }

  private func resultFromURL(_ url: String) -> NFCResult {
    return NFCResult(id: url, url: url, DateScanned: Date())
  }

  private func startBlocking(
    context: ModelContext,
    activeProfile: BlockedProfiles?
  ) {
    guard let definedProfile = activeProfile else {
      print(
        "No active profile found, calling stop blocking with no session"
      )
      return
    }

    if let strategyId = definedProfile.blockingStrategyId {
      let strategy = getStrategy(id: strategyId, context: context)
      let view = strategy.startBlocking(
        context: context,
        profile: definedProfile,
        forceStart: false
      )

      if let customView = view {
        presentCustomStrategyView(
          customView,
          presentationDetents: strategy.startViewPresentationDetents
        )
      }
    }
  }

  private func stopBlocking(context: ModelContext) {
    guard let session = activeSession else {
      print(
        "No active session found, calling stop blocking with no session"
      )
      return
    }

    if var strategyId = session.blockedProfile.blockingStrategyId {
      // In child mode every session ends with a Ctrus, whatever strategy the
      // profile was set up with — a strategy that would end it from the app
      // alone (e.g. Manual) goes through the NFC check instead.
      if ChildModeStore.isChildMode && !StrategyManager.childModeStrategyIds.contains(strategyId) {
        strategyId = NFCBlockingStrategy.id
      }

      let strategy = getStrategy(id: strategyId, context: context)
      let view = strategy.stopBlocking(context: context, session: session)

      if let customView = view {
        presentCustomStrategyView(
          customView,
          presentationDetents: [.medium, .large]
        )
      }
    }
  }

  private func scheduleReminder(profile: BlockedProfiles) {
    guard let reminderTimeInSeconds = profile.reminderTimeInSeconds else {
      return
    }

    let profileName = profile.name
    let message = profile.customReminderMessage ?? defaultReminderMessage(forProfile: profile)
    timersUtil
      .scheduleNotification(
        title: String(localized: "\(profileName) time!"),
        message: message,
        seconds: TimeInterval(reminderTimeInSeconds)
      )
  }

  private func endBreakIfRealTimeIsUp() {
    guard let session = activeSession, session.isBreakActive, breakRealAllowance > 0,
      let context = session.modelContext
    else { return }

    breakRealElapsed += TrustedClock.breakTime.trustedElapsed()
    if breakRealElapsed >= breakRealAllowance {
      stopBreak(context: context)
    }
  }

  private func endPauseIfRealTimeIsUp() {
    guard let session = activeSession, session.isPauseActive, pauseRealAllowance > 0,
      let context = session.modelContext
    else { return }

    pauseRealElapsed += TrustedClock.pauseTime.trustedElapsed()
    guard pauseRealElapsed >= pauseRealAllowance else { return }

    pauseRealAllowance = 0
    session.endPause()
    appBlocker.activateRestrictions(for: BlockedProfiles.getSnapshot(for: session.blockedProfile))
    try? context.save()
    DeviceActivityCenterUtil.removePauseTimerActivity(for: session.blockedProfile)
    WidgetCenter.shared.reloadTimelines(ofKind: "ProfileControlWidget")
    updateSessionTimes()
  }

  private func scheduleBreakReminder(
    profile: BlockedProfiles,
    durationInSeconds: TimeInterval? = nil
  ) {
    let profileName = profile.name

    // Schedule a reminder to let the user know that the break is about to end
    let breakDurationInSeconds = durationInSeconds ?? TimeInterval(profile.breakTimeInMinutes * 60)
    let breakNotificationTimeInSeconds = breakDurationInSeconds - 60
    if breakNotificationTimeInSeconds > 0 {
      timersUtil.scheduleNotification(
        title: String(localized: "Break almost over!"),
        message: String(
          localized: "Hope you enjoyed your break, starting \(profileName) in 1 minute."),
        seconds: breakNotificationTimeInSeconds,
        identifier: breakReminderIdentifier(for: profile)
      )
    }
  }

  private func breakReminderIdentifier(for profile: BlockedProfiles) -> String {
    "BreakEndReminder:\(profile.id.uuidString)"
  }

  func cleanUpGhostSchedules(context: ModelContext) {
    let allActivities = DeviceActivityCenterUtil.getDeviceActivities()
    let scheduleTimerActivity = ScheduleTimerActivity()
    let scheduleActivities = scheduleTimerActivity.getAllScheduleTimerActivities(
      from: allActivities)

    print(
      "Found \(scheduleActivities.count) schedule timer activities out of \(allActivities.count) total activities"
    )

    for activity in scheduleActivities {
      let rawValue = activity.rawValue
      guard let profileId = UUID(uuidString: rawValue) else {
        // This shouldn't happen since we filtered above, but print just in case
        print("Unexpected: failed to parse profile id from filtered activity: \(rawValue)")
        continue
      }

      do {
        if let profile = try BlockedProfiles.findProfile(byID: profileId, in: context) {
          if profile.schedule == nil {
            print(
              "Profile '\(profile.name)' has no schedule but has device activity registered. Removing ghost schedule..."
            )
            DeviceActivityCenterUtil.removeScheduleTimerActivities(for: profile)
          } else {
            print("Profile '\(profile.name)' has schedule - activity is valid ✅")

            // This only confirms the DeviceActivityCenter registration
            // itself is intact — the "starts in 5 minutes" local
            // notification is a separate registration that can get wiped
            // independently (e.g. by reinstalling the app) with nothing
            // else around to notice or fix it. Re-registering both here is
            // idempotent, so it's safe to do on every launch.
            DeviceActivityCenterUtil.scheduleTimerActivity(for: profile)
          }
        } else {
          // Profile truly doesn't exist in database
          print("No profile found for activity \(rawValue). Removing orphaned schedule...")
          DeviceActivityCenterUtil.removeScheduleTimerActivities(for: activity)
        }
      } catch {
        // Database error occurred - do NOT delete the schedule since we don't know the true state
        print(
          "Error fetching profile \(rawValue): \(error.localizedDescription). Skipping cleanup for safety."
        )
      }
    }
  }

  // Recovery path for someone who lost their Ctrus tag and has no emergency
  // breaks left. The code is fetched from recover.ctrus.pt, outside the app,
  // and is single-use.
  func unlockWithRecoveryCode(_ code: String, context: ModelContext) async
    -> RecoveryCodeVerification
  {
    // Child mode never contacts recover.ctrus.pt — only the parents end
    // sessions there.
    guard !ChildModeStore.isChildMode else {
      return .invalid
    }

    // Do not allow verification if the recovery unlock is still on cooldown
    guard recoveryUnlocksRemaining > 0 else {
      return .invalid
    }

    let result = await RecoveryCodeUtil.verifyRecoveryCode(code)

    guard case .valid = result else {
      return result
    }

    // Consume the limited recovery unlock. The 4-week cooldown starts on
    // the first unlock of the cycle — using the second one shouldn't push
    // the reset date back further.
    recoveryUnlocksRemaining = max(0, recoveryUnlocksRemaining - 1)
    if !isRecoveryCycleRunning {
      checkAndResetRecoveryUnlocks()
      recoveryCycleElapsed = 0
      isRecoveryCycleRunning = true
    }

    if let activeSession = getActiveSession(context: context) {
      let manualStrategy = getStrategy(id: ManualBlockingStrategy.id, context: context)
      _ = manualStrategy.stopBlocking(
        context: context,
        session: activeSession
      )

      self.scheduleReminder(profile: activeSession.blockedProfile)
      self.stopTimer()
    }

    // Safety net in case restrictions are active without a tracked session
    appBlocker.deactivateRestrictions()

    WidgetCenter.shared.reloadTimelines(ofKind: "ProfileControlWidget")

    return result
  }

  func resetBlockingState(context: ModelContext) {
    guard !isBlocking else {
      print("Cannot reset blocking state while a profile is active")
      return
    }

    print("Resetting blocking state...")

    // Clean up ghost schedules
    cleanUpGhostSchedules(context: context)

    // Clear all restrictions
    appBlocker.deactivateRestrictions()
    SoftUnblockGrantScheduler.stopAll()
    SoftUnblockGrantStore.clearAll()

    // Remove all break timer activities
    DeviceActivityCenterUtil.removeAllBreakTimerActivities()

    // Remove all strategy timer activities
    DeviceActivityCenterUtil.removeAllStrategyTimerActivities()

    print("Blocking state reset complete")
  }
}
