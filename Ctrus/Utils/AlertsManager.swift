import ActivityKit
import Combine
import FamilyControls
import Foundation
import UIKit
import UserNotifications

class AlertsManager: ObservableObject {
  static let shared = AlertsManager()

  @Published var alerts: [HomeAlert] = []
  @Published var selectedAlert: HomeAlert?
  /// Alarm mode's Time Sensitive notifications are off. There's no Home
  /// alert for it; child mode's log offers the way to turn them back on.
  @Published var isTimeSensitiveOff = false

  func refreshAlerts(
    profiles: [BlockedProfiles],
    authorizationStatus: AuthorizationStatus
  ) {
    var updatedAlerts: [HomeAlert] = []

    if authorizationStatus != .approved {
      updatedAlerts.append(
        HomeAlert(
          type: .screenTimeAccess,
          title: String(localized: "Screen Time access needed"),
          message: String(localized: "Blocking is paused until access is restored."),
          detailMessage:
            String(
              localized:
                "Ctrus needs Screen Time access to block apps and websites. Grant access again to restore blocking."
            ),
          primaryActionTitle: String(localized: "Allow Screen Time Access"),
          iconName: "exclamationmark.shield.fill"
        ))
    }

    // Alarm access is turned off separately from Screen Time access, in
    // Settings › Ctrus. Without it an Alarm mode schedule still starts its
    // sessions but never rings, so it needs repairing too — from Settings,
    // since the app can't ask for it again once it's been refused.
    let alarmProfilesWithoutAccess = profilesMissingAlarmAccess(in: profiles)
    notePermissionsForParents(profiles: profiles)
    updatedAlerts.append(
      contentsOf: alarmProfilesWithoutAccess.map { profile in
        HomeAlert(
          type: .alarmAccessOff(profileId: profile.id),
          title: String(localized: "Schedule needs repair"),
          message: String(localized: "\(profile.name)'s alarm is turned off."),
          detailMessage:
            String(
              localized:
                "\(profile.name)'s schedule is saved, but Ctrus's alarms have been turned off in Settings, so its alarm won't ring. Turn Alarms back on for Ctrus in Settings to repair it."
            ),
          primaryActionTitle: String(localized: "Open Settings"),
          iconName: "calendar.badge.exclamationmark"
        )
      }
    )

    // Without Screen Time access, DeviceActivityCenter can't monitor anything —
    // every schedule would show as out of sync, on top of the access alert
    // above. Fixing a schedule when there's no access to fix it with would
    // just fail anyway, so hold off until access is back.
    if authorizationStatus == .approved {
      updatedAlerts.append(
        contentsOf:
          profiles
          // One repair at a time: the alarm's, from Settings, comes first.
          .filter { profile in
            profile.scheduleIsOutOfSync
              && !alarmProfilesWithoutAccess.contains { $0.id == profile.id }
          }
          .map { profile in
            HomeAlert(
              type: .scheduleOutOfSync(profileId: profile.id),
              title: String(localized: "Schedule needs repair"),
              message: String(localized: "\(profile.name)'s schedule is not running."),
              detailMessage:
                String(
                  localized:
                    "\(profile.name)'s schedule is saved, but iOS is no longer monitoring it. This can happen when you combine Ctrus with other blocking apps (turning those off is recommended), or after turning Screen Time access off and back on."
                ),
              primaryActionTitle: String(localized: "Fix Schedule"),
              iconName: "calendar.badge.exclamationmark"
            )
          }
      )
    }

    // The system shows Alarm mode's alarm as a Live Activity, so with them
    // turned off for Ctrus it rings without ever coming up on the lock screen.
    if profiles.contains(where: { WakeAlarmManager.isAlarmProfile($0.blockingStrategyId) }),
      !ActivityAuthorizationInfo().areActivitiesEnabled
    {
      updatedAlerts.append(
        HomeAlert(
          type: .alarmLiveActivitiesOff,
          title: String(localized: "Live Activities are off"),
          message: String(localized: "Alarm mode's alarm can't show on the lock screen."),
          detailMessage: WakeAlarmManager.liveActivitiesOffMessage,
          primaryActionTitle: String(localized: "Open Settings"),
          iconName: "alarm.fill"
        ))
    }

    alerts = updatedAlerts
    clearSelectedAlertIfResolved()
    logMissingPermissionsForParents()
  }

  func present(_ alert: HomeAlert) {
    selectedAlert = alert
  }

  // Presents the "Screen Time access needed" alert if it's currently active.
  // Returns whether it was presented, so callers can bail out of whatever
  // action (e.g. starting a profile) required that access.
  @discardableResult
  func presentScreenTimeAccessAlertIfNeeded() -> Bool {
    guard let alert = alerts.first(where: { $0.type == .screenTimeAccess }) else {
      return false
    }
    present(alert)
    return true
  }

  func disabledReason(
    for alert: HomeAlert,
    profiles: [BlockedProfiles],
    isBlocking: Bool
  ) -> String? {
    switch alert.type {
    case .screenTimeAccess, .alarmLiveActivitiesOff, .alarmAccessOff:
      return nil
    case .scheduleOutOfSync(let profileId):
      if profile(with: profileId, in: profiles) == nil {
        return String(localized: "The affected profile could not be found.")
      }

      if isBlocking {
        return String(localized: "Stop the active profile before repairing this schedule.")
      }

      return nil
    }
  }

  func canRunPrimaryAction(
    for alert: HomeAlert,
    profiles: [BlockedProfiles],
    isBlocking: Bool
  ) -> Bool {
    return disabledReason(for: alert, profiles: profiles, isBlocking: isBlocking) == nil
  }

  func runPrimaryAction(
    for alert: HomeAlert,
    profiles: [BlockedProfiles],
    isBlocking: Bool,
    requestAuthorizer: RequestAuthorizer,
    onScheduleRepaired: () -> Void
  ) {
    guard canRunPrimaryAction(for: alert, profiles: profiles, isBlocking: isBlocking) else {
      return
    }

    switch alert.type {
    case .screenTimeAccess:
      requestAuthorizer.requestAuthorization()
    case .scheduleOutOfSync(let profileId):
      guard let profile = profile(with: profileId, in: profiles) else { return }
      DeviceActivityCenterUtil.scheduleTimerActivity(for: profile)
      onScheduleRepaired()
    case .alarmLiveActivitiesOff, .alarmAccessOff:
      if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
      }
    }
  }

  private func clearSelectedAlertIfResolved() {
    guard let selectedAlert else { return }
    if !alerts.contains(where: { $0.id == selectedAlert.id }) {
      self.selectedAlert = nil
    }
  }

  /// In child mode, the parents' log records Alarm mode's permissions being
  /// turned off, as it does Screen Time access.
  private func notePermissionsForParents(profiles: [BlockedProfiles]) {
    guard #available(iOS 26.0, *) else { return }
    let hasAlarmProfiles = profiles.contains {
      WakeAlarmManager.isAlarmProfile($0.blockingStrategyId) && $0.schedule?.isActive == true
    }
    ChildModeStore.notePermissions(
      alarmAccess: AlarmScheduleUtil.isAuthorized,
      liveActivities: ActivityAuthorizationInfo().areActivitiesEnabled,
      hasAlarmProfiles: hasAlarmProfiles
    )

    // Notifications turned off altogether count too: the time-sensitive ones
    // go with them.
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      let isOn =
        settings.authorizationStatus == .authorized
        && settings.timeSensitiveSetting == .enabled
      DispatchQueue.main.async {
        ChildModeStore.noteTimeSensitive(isOn: isOn, hasAlarmProfiles: hasAlarmProfiles)
        self.isTimeSensitiveOff = hasAlarmProfiles && !isOn
        if self.isTimeSensitiveOff {
          ChildModeStore.logIfMissing(.timeSensitiveTurnedOff)
        }
      }
    }
  }

  private func logMissingPermissionsForParents() {
    for alert in alerts {
      switch alert.type {
      case .screenTimeAccess: ChildModeStore.logIfMissing(.permissionRevoked)
      case .alarmAccessOff: ChildModeStore.logIfMissing(.alarmAccessRevoked)
      case .alarmLiveActivitiesOff: ChildModeStore.logIfMissing(.liveActivitiesTurnedOff)
      case .scheduleOutOfSync: break
      }
    }
  }

  private func profilesMissingAlarmAccess(in profiles: [BlockedProfiles]) -> [BlockedProfiles] {
    guard #available(iOS 26.0, *), !AlarmScheduleUtil.isAuthorized else { return [] }
    return profiles.filter {
      WakeAlarmManager.isAlarmProfile($0.blockingStrategyId) && $0.schedule?.isActive == true
    }
  }

  private func profile(with id: UUID, in profiles: [BlockedProfiles]) -> BlockedProfiles? {
    return profiles.first { $0.id == id }
  }
}
