import Foundation

struct HomeAlert: Identifiable {
  enum AlertType: Equatable {
    case screenTimeAccess
    case scheduleOutOfSync(profileId: UUID)
    case alarmLiveActivitiesOff
    case alarmAccessOff(profileId: UUID)
  }

  let type: AlertType
  let title: String
  let message: String
  let detailMessage: String
  let primaryActionTitle: String
  let iconName: String

  var id: String {
    switch type {
    case .screenTimeAccess:
      return "screen-time-access"
    case .scheduleOutOfSync(let profileId):
      return "schedule-out-of-sync-\(profileId.uuidString)"
    case .alarmLiveActivitiesOff:
      return "alarm-live-activities-off"
    case .alarmAccessOff(let profileId):
      return "alarm-access-off-\(profileId.uuidString)"
    }
  }
}
