//
//  ProfileWidgetEntry.swift
//  CtrusWidget
//
//  Created by Ali Waseem on 2025-03-11.
//

import Foundation
import WidgetKit

// MARK: - Widget Entry Model
struct ProfileWidgetEntry: TimelineEntry {
  let date: Date
  let selectedProfileId: String?
  let profileName: String?
  let activeSession: SharedData.SessionSnapshot?
  let profileSnapshot: SharedData.ProfileSnapshot?
  let deepLinkURL: URL?
  let focusMessage: String

  var isSessionActive: Bool {
    if let active = activeSession {
      return active.endTime == nil
    } else {
      return false
    }
  }

  var isBreakActive: Bool {
    guard let session = activeSession else { return false }
    return session.breakStartTime != nil && session.breakEndTime == nil
  }

  // Mirrors SessionTimeCalculator.expectedEndTime's break branch, using the
  // lightweight session/profile snapshots available to the widget.
  var breakEndDate: Date? {
    guard isBreakActive,
      let session = activeSession,
      let breakStartTime = session.breakStartTime,
      let profile = profileSnapshot
    else {
      return nil
    }

    let totalAllowance = TimeInterval(profile.breakTimeInMinutes * 60)

    if profile.allowMultipleBreaks == true {
      let usedBefore = session.usedBreakDurationInSeconds ?? 0
      let remainingAtStart = max(0, totalAllowance - usedBefore)
      return breakStartTime.addingTimeInterval(remainingAtStart)
    }

    return breakStartTime.addingTimeInterval(totalAllowance)
  }

  var isPauseActive: Bool {
    guard let session = activeSession else { return false }
    return session.pauseStartTime != nil && session.pauseEndTime == nil
  }

  var sessionStartTime: Date? {
    return activeSession?.startTime
  }

  /// When a timed session stops on its own: a timer, or Ctrus NFC with an end
  /// time. Mirrors SessionTimeCalculator's timer branch. Spelled out: the
  /// strategy types aren't part of the widget.
  var sessionEndDate: Date? {
    guard isSessionActive,
      let session = activeSession,
      let profile = profileSnapshot,
      profile.id == session.blockedProfileId,
      let strategyId = profile.blockingStrategyId,
      Self.timerStrategyIds.contains(strategyId),
      let strategyData = profile.strategyData
    else {
      return nil
    }

    let timer = try? JSONDecoder().decode(TimerData.self, from: strategyData)
    if strategyId == "NFCBlockingStrategy", timer?.endHour == nil {
      return nil
    }
    let minutes = timer?.durationInMinutes ?? 15
    return session.startTime.addingTimeInterval(TimeInterval(minutes * 60))
  }

  /// Counts down to the end of a timed session, otherwise up from its start.
  var sessionTimerDate: Date? {
    sessionEndDate ?? sessionStartTime
  }

  private static let timerStrategyIds: Set<String> = [
    "NFCBlockingStrategy", "NFCTimerBlockingStrategy", "ShortcutTimerBlockingStrategy",
  ]

  private struct TimerData: Decodable {
    let durationInMinutes: Int
    let endHour: Int?
  }
}
