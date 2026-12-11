import FamilyControls
import SwiftUI

private struct ProfileFieldDivider: View {
  var isVisible: Bool

  var body: some View {
    if isVisible {
      Divider()
    }
  }
}

struct BlockedProfileNameFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool
  var showsFieldLabels: Bool = true

  var body: some View {
    TextField(
      showsFieldLabels ? "Profile Name" : "",
      text: $draft.name,
      prompt: Text("Profile Name")
    )
    .textContentType(.none)
    .disabled(disabled)
  }
}

struct BlockedProfileNameSection: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool

  var body: some View {
    Section("Name") {
      BlockedProfileNameFields(draft: draft, disabled: disabled)
    }
  }
}

struct BlockedProfileStrategyFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool
  var showsSeparators: Bool = false
  private let scheduleStrategy: BlockingStrategy = ScheduleBlockingStrategy()
  private let alarmStrategy: BlockingStrategy = AlarmBlockingStrategy()

  var body: some View {
    ForEach(Array(StrategyManager.pickerStrategies.enumerated()), id: \.element.name) {
      index, strategy in
      if index > 0 {
        ProfileFieldDivider(isVisible: showsSeparators)
      }

      StrategyRow(
        strategy: strategy,
        isSelected: draft.selectedStrategy?.getIdentifier() == strategy.getIdentifier(),
        onTap: {
          draft.selectedStrategy = strategy
        }
      )
      .disabled(disabled)
    }

    ProfileFieldDivider(isVisible: showsSeparators)

    StrategyRow(
      strategy: scheduleStrategy,
      // Not `useSchedule`, which Alarm mode shares.
      isSelected: draft.selectedStrategy?.getIdentifier() == ScheduleBlockingStrategy.id,
      onTap: {
        draft.selectedStrategy = ScheduleBlockingStrategy()
      }
    )
    .disabled(disabled)

    // Alarm mode needs AlarmKit, which only exists from iOS 26.
    if #available(iOS 26.0, *) {
      ProfileFieldDivider(isVisible: showsSeparators)

      StrategyRow(
        strategy: alarmStrategy,
        isSelected: draft.useAlarm,
        onTap: {
          draft.selectedStrategy = AlarmBlockingStrategy()
        }
      )
      .disabled(disabled)
    }
  }
}

/// Ctrus NFC's optional end time, in its own section once the mode is picked.
struct BlockedProfileEndTimeFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  @EnvironmentObject private var themeManager: ThemeManager
  var disabled: Bool
  var showsSeparators: Bool = false

  var body: some View {
    // Two options, one always on: turning either off turns the other on.
    CustomToggle(
      title: String(localized: "Only With Your Ctrus"),
      description: String(localized: "The session runs until you scan your Ctrus."),
      isOn: Binding(get: { !draft.endsAtTime }, set: { draft.endsAtTime = !$0 }),
      isDisabled: disabled
    )

    ProfileFieldDivider(isVisible: showsSeparators)

    CustomToggle(
      title: String(localized: "At a Set Time"),
      description: String(
        localized: "The session ends on its own at this time. Your Ctrus can still end it sooner."),
      isOn: $draft.endsAtTime,
      isDisabled: disabled
    )

    if draft.endsAtTime {
      ProfileFieldDivider(isVisible: showsSeparators)

      DatePicker(
        String(localized: "Ends At"),
        selection: endTimeBinding,
        displayedComponents: .hourAndMinute
      )
      .tint(themeManager.themeColor)
      .disabled(disabled)
    }
  }

  private var endTimeBinding: Binding<Date> {
    Binding(
      get: {
        Calendar.current.date(
          bySettingHour: draft.endHour, minute: draft.endMinute, second: 0, of: Date()) ?? Date()
      },
      set: { newValue in
        let components = Calendar.current.dateComponents([.hour, .minute], from: newValue)
        draft.endHour = components.hour ?? draft.endHour
        draft.endMinute = components.minute ?? draft.endMinute
      }
    )
  }
}

struct BlockedProfileStrategySection: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool

  var body: some View {
    Section {
      BlockedProfileStrategyFields(
        draft: draft,
        disabled: disabled
      )
    } header: {
      Text("Blocking Strategy")
    }
  }
}

struct BlockedProfileAppsFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  @Binding var showingActivityPicker: Bool
  var disabled: Bool
  var showsSeparators: Bool = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      BlockedProfileAppSelector(
        selection: draft.selectedActivity,
        buttonAction: { showingActivityPicker = true },
        allowMode: draft.enableAllowMode,
        disabled: disabled
      )

      // iOS doesn't always shield every app in a chosen category.
      if !draft.enableAllowMode {
        Text(
          "If an app isn't blocked when you choose its whole category, open the category and select its apps one by one instead."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }

    ProfileFieldDivider(isVisible: showsSeparators)

    CustomToggle(
      title: String(localized: "Allow Only Selected Apps"),
      description:
        String(
          localized:
            "Only selected apps stay available during sessions. Turning this on clears your blocked-app selection."
        ),
      isOn: $draft.enableAllowMode,
      isDisabled: disabled
    )

    ProfileFieldDivider(isVisible: showsSeparators)

    CustomToggle(
      title: String(localized: "Block Websites in Safari"),
      description:
        String(
          localized: "Also block selected websites in Safari. When off, Safari stays unrestricted."
        ),
      isOn: $draft.enableSafariBlocking,
      isDisabled: disabled
    )
    .onChange(of: draft.enableAllowMode) { _, newValue in
      draft.selectedActivity = FamilyActivitySelection(includeEntireCategory: newValue)
    }
  }
}

struct BlockedProfileAppsSection: View {
  @ObservedObject var draft: BlockedProfileDraft
  @Binding var showingActivityPicker: Bool
  var disabled: Bool

  var body: some View {
    Section(
      draft.enableAllowMode ? String(localized: "Allowed Apps") : String(localized: "Blocked Apps")
    ) {
      BlockedProfileAppsFields(
        draft: draft,
        showingActivityPicker: $showingActivityPicker,
        disabled: disabled
      )
    }
  }
}

struct BlockedProfileDomainsFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  @Binding var showingDomainPicker: Bool
  var disabled: Bool
  var showsSeparators: Bool = false

  var body: some View {
    BlockedProfileDomainSelector(
      domains: draft.domains,
      buttonAction: { showingDomainPicker = true },
      allowMode: draft.enableAllowModeDomain,
      disabled: disabled
    )

    ProfileFieldDivider(isVisible: showsSeparators)

    CustomToggle(
      title: String(localized: "Allow Only Selected Domains"),
      description:
        String(
          localized:
            "Only selected domains stay available during sessions. Turning this on clears your blocked-domain selection."
        ),
      isOn: $draft.enableAllowModeDomain,
      isDisabled: disabled
    )

    ProfileFieldDivider(isVisible: showsSeparators)

    CustomToggle(
      title: String(localized: "Block Adult Websites"),
      description:
        String(
          localized:
            "Use Apple's adult-content filter during sessions. You can still add extra domains to block."
        ),
      isOn: $draft.enableAdultContentBlocking,
      isDisabled: disabled
    )
    .onChange(of: draft.enableAllowModeDomain) { _, newValue in
      if newValue {
        draft.enableAdultContentBlocking = false
      }
    }
    .onChange(of: draft.enableAdultContentBlocking) { _, newValue in
      if newValue {
        draft.enableAllowModeDomain = false
      }
    }
  }
}

struct BlockedProfileDomainsSection: View {
  @ObservedObject var draft: BlockedProfileDraft
  @Binding var showingDomainPicker: Bool
  var disabled: Bool

  var body: some View {
    Section(
      draft.enableAllowModeDomain
        ? String(localized: "Allowed Domains") : String(localized: "Blocked Domains")
    ) {
      BlockedProfileDomainsFields(
        draft: draft,
        showingDomainPicker: $showingDomainPicker,
        disabled: disabled
      )
    }
  }
}

struct BlockedProfileStrictUnlocksFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool

  var body: some View {
    if draft.isChildMode {
      ChildModeProfileTagFields(draft: draft, disabled: disabled)
    } else {
      BlockedProfilePhysicalUnblockSelector(
        physicalUnblockItems: $draft.physicalUnblockItems,
        disabled: disabled
      )
    }
  }
}

/// Child mode's Ctrus step: the parents' Ctrus is always there and can't be
/// changed here; the child's own Ctrus is optional.
struct ChildModeProfileTagFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  @EnvironmentObject private var themeManager: ThemeManager
  var disabled: Bool

  @State private var tagReader = TagReader()

  var body: some View {
    HStack {
      themedLabel("Parents' Ctrus")
      Spacer()
      Image(systemName: "checkmark.circle.fill")
        .foregroundStyle(themeManager.themeColor)
    }

    if draft.childTag != nil {
      HStack {
        themedLabel("Child's Ctrus")
        Spacer()
        Button {
          draft.childTag = nil
          draft.childTagCanStop = false
        } label: {
          Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.red)
        .disabled(disabled)
        .accessibilityLabel(String(localized: "Remove"))
      }

      Toggle(
        String(localized: "The child's Ctrus can also end the session"),
        isOn: $draft.childTagCanStop
      )
      .tint(themeManager.themeColor)
      .disabled(disabled)
    } else {
      Button {
        tagReader.read(
          prompt: String(localized: "Add the Child's Ctrus"),
          requiresGenuineCtrus: true,
          // A parents' Ctrus is already the master key; it can't be the child's
          // too. Easy to mix up with several Ctrus about, so the scan says so.
          rejectionMessage: { result in
            ChildModeStore.isParentTag(uid: result.id)
              ? String(localized: "That's the parents' Ctrus")
              : nil
          }
        ) { result in
          draft.childTag = ChildTag(
            uid: ChildModeStore.normalizedUID(result.id), url: result.url)
        }
      } label: {
        Label("Add the Child's Ctrus", systemImage: "plus")
      }
      .foregroundStyle(themeManager.themeColor)
      .disabled(disabled)
    }
  }

  private func themedLabel(_ title: LocalizedStringKey) -> some View {
    Label {
      Text(title)
    } icon: {
      Image(systemName: "wave.3.right")
        .foregroundStyle(themeManager.themeColor)
    }
  }
}

/// The fixed note every child mode profile shows.
struct ChildModeSessionLimitNote: View {
  var body: some View {
    Label {
      Text("In Child Mode, sessions end on their own after 24 hours.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    } icon: {
      Image(systemName: "clock")
        .foregroundStyle(.secondary)
    }
    // A list lines the separator up with a label's text, not its icon; this
    // starts it at the row's edge like the other rows.
    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
  }
}

struct BlockedProfileStrictUnlocksSection: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool

  var body: some View {
    Section("Physical Unlocks") {
      BlockedProfileStrictUnlocksFields(draft: draft, disabled: disabled)
    }
  }
}

struct BlockedProfileScheduleFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  @EnvironmentObject private var themeManager: ThemeManager
  var disabled: Bool
  var showsSeparators: Bool = false

  var body: some View {
    if draft.useAlarm {
      CustomToggle(
        title: String(localized: "Ring Only Once"),
        description: String(
          localized:
            "Rings the next time the end time comes around. Once you stop it, this profile is deleted."
        ),
        isOn: $draft.isOneTimeAlarm,
        isDisabled: disabled
      )

      ProfileFieldDivider(isVisible: showsSeparators)
    }

    if !draft.useOneTimeAlarm {
      weekdaySelector

      if draft.useAlarm && !draft.schedule.days.isEmpty {
        Text(
          "The alarm rings \(draft.schedule.alarmDaysText()) at \(draft.schedule.alarmTimeText)"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }

      ProfileFieldDivider(isVisible: showsSeparators)
    }

    DatePicker(
      String(localized: "Start Time"),
      selection: startTimeBinding,
      displayedComponents: .hourAndMinute
    )
    .tint(themeManager.themeColor)
    .disabled(disabled)

    // Schedule mode has no duration: it runs until the Ctrus is scanned.
    if draft.useAlarm {
      ProfileFieldDivider(isVisible: showsSeparators)

      alarmFields
    }

    // A one-time alarm has no later sessions to skip.
    if !draft.useOneTimeAlarm {
      ProfileFieldDivider(isVisible: showsSeparators)

      skipSessionsBlock
    }
  }

  @ViewBuilder
  private var alarmFields: some View {
    VStack(alignment: .leading, spacing: 6) {
      DatePicker(
        String(localized: "End Time"),
        selection: alarmTimeBinding,
        displayedComponents: .hourAndMinute
      )
      .tint(themeManager.themeColor)
      .disabled(disabled)

      if !draft.schedule.hasValidAlarmTime {
        Text("The end time must be different from the start time.")
          .font(.caption)
          .foregroundStyle(.red)
      }
    }

    // Child mode caps every session at 24 hours, so it says so right here.
    if draft.isChildMode {
      ChildModeSessionLimitNote()
    }

    ProfileFieldDivider(isVisible: showsSeparators)

    // A menu rather than a picker, so choosing a sound again still plays it.
    HStack {
      Text("Alarm Sound")
        .foregroundStyle(.primary)

      Spacer()

      Menu {
        ForEach(WakeAlarmManager.availableSounds, id: \.self) { soundId in
          Button {
            draft.schedule.alarmSound = soundId
            WakeAlarmManager.shared.previewSound(soundId)
          } label: {
            if soundId == draft.schedule.alarmSoundId {
              Label(WakeAlarmManager.soundTitle(for: soundId), systemImage: "checkmark")
            } else {
              Text(WakeAlarmManager.soundTitle(for: soundId))
            }
          }
        }
      } label: {
        HStack(spacing: 4) {
          Text(WakeAlarmManager.soundTitle(for: draft.schedule.alarmSoundId))
          Image(systemName: "chevron.up.chevron.down")
            .font(.caption)
        }
      }
      // A menu's label takes the tint over its own style, so it's themed
      // like the start and end times.
      .tint(themeManager.themeColor)
    }
    .disabled(disabled)

    ProfileFieldDivider(isVisible: showsSeparators)

    BlockedProfileSnoozeFields(
      draft: draft, disabled: disabled, showsSeparators: showsSeparators)
  }

  private var alarmTimeBinding: Binding<Date> {
    Binding(
      get: {
        dateFrom(hour: draft.schedule.alarmTime.hour, minute: draft.schedule.alarmTime.minute)
      },
      set: { newValue in
        let components = Calendar.current.dateComponents([.hour, .minute], from: newValue)
        draft.schedule.alarmHour = components.hour ?? draft.schedule.alarmTime.hour
        draft.schedule.alarmMinute = components.minute ?? draft.schedule.alarmTime.minute
      }
    )
  }

  private var skipSessionsBlock: some View {
    VStack(alignment: .leading, spacing: 10) {
      Toggle(String(localized: "Allow Skipping Sessions"), isOn: $draft.allowSkip)
        .tint(themeManager.themeColor)
        .disabled(disabled)

      Text("You'll find this option in the profile's ⋯ menu.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 4)
  }

  private var weekdaySelector: some View {
    HStack(spacing: 0) {
      ForEach(Weekday.allCases, id: \.self) { day in
        let isSelected = draft.schedule.days.contains(day)

        Button(action: { toggle(day) }) {
          Text(day.shortLabel)
            .font(.subheadline)
            .fontWeight(.semibold)
            .frame(width: 42, height: 42)
            .background(isSelected ? themeManager.themeColor : Color.secondary.opacity(0.14))
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .frame(maxWidth: .infinity)
      }
    }
    // The chips fill the row edge to edge, so the list would otherwise inset
    // the separator under them instead of lining it up with the rows below.
    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
  }

  private func toggle(_ day: Weekday) {
    if let index = draft.schedule.days.firstIndex(of: day) {
      draft.schedule.days.remove(at: index)
    } else {
      draft.schedule.days.append(day)
    }
  }

  private var startTimeBinding: Binding<Date> {
    Binding(
      get: { dateFrom(hour: draft.schedule.startHour, minute: draft.schedule.startMinute) },
      set: { newValue in
        let components = Calendar.current.dateComponents([.hour, .minute], from: newValue)
        draft.schedule.startHour = components.hour ?? draft.schedule.startHour
        draft.schedule.startMinute = components.minute ?? draft.schedule.startMinute
      }
    )
  }

  private func dateFrom(hour: Int, minute: Int) -> Date {
    Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
  }
}

struct BlockedProfileEndTimeSection: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool

  var body: some View {
    Section("End Time") {
      BlockedProfileEndTimeFields(draft: draft, disabled: disabled)
    }
  }
}

struct BlockedProfileScheduleSection: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool

  var body: some View {
    Section("Schedule") {
      BlockedProfileScheduleFields(draft: draft, disabled: disabled)
    }
  }
}

struct BlockedProfileBreaksFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  @EnvironmentObject private var themeManager: ThemeManager
  var disabled: Bool
  var showsSeparators: Bool = false

  @ViewBuilder
  var body: some View {
    if draft.selectedStrategyAllowsTimedBreaks {
      CustomToggle(
        title: String(localized: "Allow Timed Breaks"),
        description: draft.useAlarm
          ? String(
            localized:
              "Get your apps back for a while during the session. The break ends on its own, and the alarm still rings at the end time."
          )
          : String(
            localized:
              "Take a break during your session. The break will automatically end after the selected duration."
          ),
        isOn: $draft.enableBreaks,
        isDisabled: disabled
      )

      if draft.enableBreaks {
        ProfileFieldDivider(isVisible: showsSeparators)

        breakDurationPicker

        ProfileFieldDivider(isVisible: showsSeparators)

        CustomToggle(
          title: String(localized: "Allow Multiple Breaks"),
          description: String(
            localized: "Take multiple breaks until your total break duration is used."),
          isOn: $draft.allowMultipleBreaks,
          isDisabled: disabled
        )
      }
    } else {
      ProfileFieldNotice(
        title: String(localized: "Breaks Are Off for Temporary Access"),
        message:
          String(
            localized:
              "This strategy already gives short opens for blocked apps and categories, so timed breaks are not needed for this profile."
          )
      )
    }
  }

  private var breakDurationPicker: some View {
    // Its own labeled row, like Snooze Duration, so the guided flow shows the label too.
    HStack {
      Text("Break Duration")

      Spacer()

      Picker("Break Duration", selection: $draft.breakTimeInMinutes) {
        Text("5 minutes").tag(5)
        Text("10 minutes").tag(10)
        Text("15 minutes").tag(15)
      }
      .labelsHidden()
      .pickerStyle(.menu)
      .tint(themeManager.themeColor)
    }
    .disabled(disabled)
  }
}

struct BlockedProfileBreaksSection: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool

  var body: some View {
    Section("Breaks") {
      BlockedProfileBreaksFields(draft: draft, disabled: disabled)
    }
  }
}

struct BlockedProfileSnoozeFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  @EnvironmentObject private var themeManager: ThemeManager
  var disabled: Bool
  var showsSeparators: Bool = false

  @ViewBuilder
  var body: some View {
    CustomToggle(
      title: String(localized: "Snooze"),
      description: String(
        localized: "Snooze silences the alarm for a while. Then it rings again."),
      isOn: $draft.enableSnooze,
      isDisabled: disabled
    )

    if draft.enableSnooze {
      ProfileFieldDivider(isVisible: showsSeparators)

      // Its own labeled row, like Duration: outside a Form (the guided flow)
      // a menu picker drops its label and shows only the value.
      HStack {
        Text("Snooze Duration")

        Spacer()

        Picker("Snooze Duration", selection: $draft.schedule.alarmSnoozeMinutes) {
          ForEach(BlockedProfileSchedule.availableSnoozeMinutes, id: \.self) { minutes in
            Text(
              minutes == 1
                ? String(localized: "1 minute") : String(localized: "\(minutes) minutes")
            )
            .tag(minutes)
          }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .tint(themeManager.themeColor)
      }
      .disabled(disabled)

      ProfileFieldDivider(isVisible: showsSeparators)

      HStack {
        Text("Snooze Limit")

        Spacer()

        Picker("Snooze Limit", selection: $draft.schedule.alarmSnoozeLimit) {
          ForEach(BlockedProfileSchedule.availableSnoozeLimits, id: \.self) { limit in
            Text(
              limit == BlockedProfileSchedule.unlimitedSnoozes
                ? String(localized: "Unlimited") : "\(limit)"
            )
            .tag(limit)
          }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .tint(themeManager.themeColor)
      }
      .disabled(disabled)
    }
  }
}

private struct ProfileFieldNotice: View {
  let title: String
  let message: String

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title)
        .font(.subheadline)
        .fontWeight(.semibold)
        .foregroundStyle(.primary)

      Text(message)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 4)
  }
}

struct BlockedProfileStrictSafeguardsFields: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool
  var showsSeparators: Bool = false

  var body: some View {
    CustomToggle(
      title: String(localized: "Prevent App Deletion"),
      description:
        String(localized: "Stop apps from being deleted during sessions, including Ctrus."),
      isOn: $draft.enableStrictMode,
      isDisabled: disabled
    )

    ProfileFieldDivider(isVisible: showsSeparators)

    CustomToggle(
      title: String(localized: "Prevent New App Installs"),
      description:
        String(localized: "Stop new apps from being installed during sessions."),
      isOn: $draft.enableBlockAppInstallation,
      isDisabled: disabled
    )
  }
}

struct BlockedProfileStrictSafeguardsSection: View {
  @ObservedObject var draft: BlockedProfileDraft
  var disabled: Bool

  var body: some View {
    Section("Session Protection") {
      BlockedProfileStrictSafeguardsFields(draft: draft, disabled: disabled)
    }
  }
}
