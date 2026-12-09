import SwiftData
import SwiftUI

class NFCBlockingStrategy: BlockingStrategy {
  static var id: String = "NFCBlockingStrategy"

  var name: String = String(localized: "Ctrus NFC")
  var description: String = String(
    localized:
      "Start the session with your Ctrus. End it with your Ctrus too, or choose a time for it to stop on its own."
  )
  var color: Color = .yellow
  var pickerCategory: BlockingStrategyPickerCategory = .mostPopular

  var usesNFC: Bool = true
  var requiresSameCodeToStop: Bool = true

  var onSessionCreation: ((SessionStatus) -> Void)?
  var onErrorMessage: ((String) -> Void)?

  private let nfcScanner: NFCScannerUtil = NFCScannerUtil()
  private let appBlocker: AppBlockerUtil = AppBlockerUtil()

  func getIdentifier() -> String {
    return NFCBlockingStrategy.id
  }

  func startBlocking(
    context: ModelContext,
    profile: BlockedProfiles,
    forceStart: Bool?
  ) -> (any View)? {
    nfcScanner.onTagScanned = { tag in
      let endsAtTime = Self.prepareEndTime(for: profile, in: context)

      self.appBlocker.activateRestrictions(for: BlockedProfiles.getSnapshot(for: profile))

      let tag = tag.url ?? tag.id
      let activeSession =
        BlockedProfileSession
        .createSession(
          in: context,
          withTag: tag,
          withProfile: profile,
          forceStart: forceStart ?? false
        )

      if endsAtTime {
        DeviceActivityCenterUtil.startStrategyTimerActivity(for: profile)
      }

      self.onSessionCreation?(.started(activeSession))
    }

    nfcScanner.scan(profileName: profile.name)

    return nil
  }

  func stopBlocking(
    context: ModelContext,
    session: BlockedProfileSession
  ) -> (any View)? {
    nfcScanner.onTagScanned = { scanned in
      let tag = scanned.url ?? scanned.id

      if ChildModeStore.isChildMode {
        guard session.blockedProfile.childModeAllowsEnding(withTagId: scanned.id) else {
          self.onErrorMessage?(
            String(localized: "This is not allowed to unblock this profile.")
          )
          return
        }
      } else if session.blockedProfile.hasPhysicalUnblockItem(ofType: .nfc) {
        if !session.blockedProfile.canUnblock(withCode: tag, type: .nfc) {
          self.onErrorMessage?(
            String(localized: "This is not allowed to unblock this profile.")
          )
          return
        }
      } else if !session.forceStarted && session.tag != tag {
        // No physical unblock tag - must use original session tag (unless force started)
        self.onErrorMessage?(
          String(localized: "You must scan the original tag to stop focus")
        )
        return
      }

      session.endSession()
      try? context.save()
      self.appBlocker.deactivateRestrictions()

      self.onSessionCreation?(.ended(session.blockedProfile))
    }

    nfcScanner.scan(profileName: session.blockedProfile.name)

    return nil
  }

  /// With an end time set, works out how long this session runs until then and
  /// stores it, before the session is created, so the countdown, the timer
  /// that ends it and child mode's real-time check all read the same length.
  private static func prepareEndTime(for profile: BlockedProfiles, in context: ModelContext) -> Bool
  {
    guard profile.blockingStrategyId == NFCBlockingStrategy.id,
      let strategyData = profile.strategyData
    else { return false }
    var timerData = StrategyTimerData.toStrategyTimerData(from: strategyData)
    guard let endHour = timerData.endHour, let endMinute = timerData.endMinute else {
      return false
    }

    timerData.durationInMinutes = StrategyTimerData.minutesUntil(hour: endHour, minute: endMinute)
    profile.strategyData = StrategyTimerData.toData(from: timerData)
    BlockedProfiles.updateSnapshot(for: profile)
    try? context.save()
    return true
  }
}
