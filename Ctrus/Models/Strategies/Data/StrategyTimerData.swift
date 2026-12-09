import SwiftUI

struct StrategyTimerData: Codable {
  var durationInMinutes: Int
  var hideStopButton: Bool

  // Ctrus NFC only: the time of day the session stops on its own. The
  // duration above is worked out from it each time a session starts.
  var endHour: Int? = nil
  var endMinute: Int? = nil

  var hasEndTime: Bool {
    endHour != nil && endMinute != nil
  }

  static func toStrategyTimerData(from data: Data) -> StrategyTimerData {
    do {
      return try JSONDecoder().decode(StrategyTimerData.self, from: data)
    } catch {
      // If decoding fails, return a default with 15 minutes
      return StrategyTimerData(durationInMinutes: 15, hideStopButton: false)
    }
  }

  static func toData(from data: StrategyTimerData) -> Data? {
    return try? JSONEncoder().encode(data)
  }

  /// Whole minutes until the clock next reads `hour:minute`. A time that has
  /// already gone by today is tomorrow's.
  static func minutesUntil(
    hour: Int, minute: Int, from date: Date = Date(), calendar: Calendar = .current
  ) -> Int {
    guard
      let end = calendar.nextDate(
        after: date, matching: DateComponents(hour: hour, minute: minute, second: 0),
        matchingPolicy: .nextTime)
    else { return 24 * 60 }
    return max(1, Int((end.timeIntervalSince(date) / 60).rounded(.up)))
  }
}
