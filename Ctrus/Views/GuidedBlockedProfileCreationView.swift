import FamilyControls
import SwiftData
import SwiftUI

private enum GuidedProfileStep: Int, Identifiable {
  case name
  case strategy
  case endTime
  case apps
  case domains
  case strictUnlocks
  case schedule
  case breaks
  case strictSafeguards
  case review

  var id: Int { rawValue }

  var title: String {
    switch self {
    case .name:
      return "Name"
    case .strategy:
      return "Method"
    case .endTime:
      return "End"
    case .apps:
      return "Apps"
    case .domains:
      return "Websites"
    case .strictUnlocks:
      return "Unlocks"
    case .schedule:
      return "Schedule"
    case .breaks:
      return "Breaks"
    case .strictSafeguards:
      return "Protection"
    case .review:
      return "Review"
    }
  }

  var introTitle: String {
    switch self {
    case .name:
      return String(localized: "Name This Profile")
    case .strategy:
      return String(localized: "Choose How It Starts")
    case .endTime:
      return String(localized: "Choose How It Ends")
    case .apps:
      return String(localized: "Choose Apps and How to Block Them")
    case .domains:
      return String(localized: "Choose Domains and How to Block Them")
    case .strictUnlocks:
      return String(localized: "Set Your Ctrus")
    case .schedule:
      return String(localized: "Set Your Schedule")
    case .breaks:
      return String(localized: "Allow Breaks")
    case .strictSafeguards:
      return String(localized: "Choose Session Protection")
    case .review:
      return String(localized: "Review Your Profile")
    }
  }

  var introDescription: String {
    switch self {
    case .name:
      return String(
        localized: "Profiles group the apps, websites, and rules you want to use together.")
    case .strategy:
      return String(localized: "Pick the blocking method that fits this profile.")
    case .endTime:
      return String(
        localized:
          "Your Ctrus always ends the session. You can also have it end on its own at a set time.")
    case .apps:
      return String(
        localized: "Select the apps or categories this profile should restrict or allow.")
    case .domains:
      return String(
        localized: "Add specific domains and decide whether Safari website blocking applies.")
    case .strictUnlocks:
      return String(
        localized:
          "You'll need to bring your iPhone close to your Ctrus to scan it before you can continue."
      )
    case .schedule:
      return String(
        localized:
          "Choose the days of the week and start time this profile should turn on by itself."
      )
    case .breaks:
      return String(
        localized: "Timed breaks let you pause once during a session without ending the profile.")
    case .strictSafeguards:
      return String(
        localized:
          "These settings make it harder to work around restrictions by deleting or installing apps."
      )
    case .review:
      return String(localized: "Create the profile now, or go back to adjust any section.")
    }
  }
}

struct GuidedBlockedProfileCreationView: View {
  @Environment(\.modelContext) private var modelContext
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject private var themeManager: ThemeManager

  let onBackFromFirst: (() -> Void)?

  @StateObject private var draft = BlockedProfileDraft()

  @State private var currentStep: GuidedProfileStep = .name
  @State private var showingActivityPicker = false
  @State private var showingDomainPicker = false
  @State private var alertIdentifier: AlertIdentifier?
  @State private var parentConfirmationRequest: ParentConfirmationRequest? = nil
  @State private var navigationDirection: CGFloat = 1

  private var steps: [GuidedProfileStep] {
    var result: [GuidedProfileStep] = [.name, .strategy]

    if draft.useEndTime {
      result.append(.endTime)
    }

    if draft.useSchedule {
      result.append(.schedule)
    }

    result.append(
      contentsOf: [.apps, .domains, .strictUnlocks, .breaks, .strictSafeguards, .review])
    return result
  }

  private var currentStepIndex: Int {
    return steps.firstIndex(of: currentStep) ?? 0
  }

  private var isFirstStep: Bool {
    return currentStepIndex == 0
  }

  private var isLastStep: Bool {
    return currentStepIndex == steps.count - 1
  }

  private var canContinue: Bool {
    switch currentStep {
    case .name:
      return draft.isValid
    case .strictUnlocks:
      return draft.hasRequiredUnlocks
    case .schedule:
      return draft.hasValidSchedule
    default:
      return true
    }
  }

  private var stepAnimation: Animation {
    .spring(response: 0.28, dampingFraction: 0.84, blendDuration: 0.04)
  }

  private var stepTransition: AnyTransition {
    let insertionEdge: Edge = navigationDirection > 0 ? .bottom : .top
    let removalEdge: Edge = navigationDirection > 0 ? .top : .bottom

    return .asymmetric(
      insertion: .move(edge: insertionEdge)
        .combined(with: .opacity)
        .combined(with: .scale(scale: 0.985, anchor: .top)),
      removal: .move(edge: removalEdge)
        .combined(with: .opacity)
    )
  }

  init(onBackFromFirst: (() -> Void)? = nil) {
    self.onBackFromFirst = onBackFromFirst
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            stepIntroHeader
              .id("header-\(currentStep.id)")
              .transition(stepTransition)

            stepContent
              .id("content-\(currentStep.id)")
              .transition(stepTransition)
          }
        }
        .animation(stepAnimation, value: currentStep)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))

        stepControls
      }
      .background(Color(.systemGroupedBackground).ignoresSafeArea())
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button(action: handleBackAction) {
            Label("Back", systemImage: "chevron.left")
          }
        }

        ToolbarItem(placement: .topBarTrailing) {
          Button(action: { dismiss() }) {
            Image(systemName: "xmark")
          }
          .accessibilityLabel("Cancel")
        }
      }
      .sheet(isPresented: $showingActivityPicker) {
        AppPicker(
          selection: $draft.selectedActivity,
          isPresented: $showingActivityPicker,
          allowMode: draft.enableAllowMode
        )
      }
      .sheet(isPresented: $showingDomainPicker) {
        DomainPicker(
          domains: $draft.domains,
          isPresented: $showingDomainPicker,
          allowMode: draft.enableAllowModeDomain
        )
      }
      .parentConfirmation($parentConfirmationRequest)
      .alert(item: $alertIdentifier) { alert in
        Alert(
          title: Text("Error"),
          message: Text(alert.errorMessage ?? "An unknown error occurred"),
          dismissButton: .default(Text("OK"))
        )
      }
    }
  }

  private var stepIntroHeader: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Step \(currentStepIndex + 1) of \(steps.count)")
        .font(.caption)
        .fontWeight(.semibold)
        .foregroundStyle(.primary)
        .padding(.leading, 1)
        .contentTransition(.numericText())
        .animation(.easeInOut(duration: 0.16), value: currentStepIndex)

      Text(currentStepIntroTitle)
        .font(.largeTitle)
        .fontWeight(.bold)
        .foregroundStyle(.primary)
        .contentTransition(.interpolate)

      if !currentStepIntroDescription.isEmpty {
        Text(currentStepIntroDescription)
          .font(.body)
          .foregroundStyle(.secondary)
          .lineSpacing(3)
          .contentTransition(.interpolate)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 20)
    .padding(.top, 20)
    .padding(.bottom, 28)
  }

  private var currentStepIntroTitle: String {
    if currentStep == .breaks && !draft.selectedStrategyAllowsTimedBreaks {
      return String(localized: "Breaks Are Off")
    }

    return currentStep.introTitle
  }

  private var currentStepIntroDescription: String {
    if currentStep == .breaks && !draft.selectedStrategyAllowsTimedBreaks {
      return String(
        localized:
          "Temporary Access already gives short opens for blocked apps and categories, so timed breaks are not needed."
      )
    }

    return currentStep.introDescription
  }

  @ViewBuilder
  private var stepContent: some View {
    switch currentStep {
    case .name:
      guidedCard(title: "Name") {
        BlockedProfileNameFields(
          draft: draft,
          disabled: false,
          showsFieldLabels: false
        )
      }

    case .strategy:
      guidedCard(title: "Blocking Strategy") {
        BlockedProfileStrategyFields(
          draft: draft,
          disabled: false,
          showsSeparators: true
        )
      }

    case .apps:
      guidedCard(title: (draft.enableAllowMode ? "Allowed" : "Blocked") + " Apps") {
        BlockedProfileAppsFields(
          draft: draft,
          showingActivityPicker: $showingActivityPicker,
          disabled: false,
          showsSeparators: true
        )
      }

    case .domains:
      guidedCard(title: (draft.enableAllowModeDomain ? "Allowed" : "Blocked") + " Domains") {
        BlockedProfileDomainsFields(
          draft: draft,
          showingDomainPicker: $showingDomainPicker,
          disabled: false,
          showsSeparators: true
        )
      }

    case .strictUnlocks:
      guidedCard(title: "Physical Unlocks") {
        BlockedProfileStrictUnlocksFields(draft: draft, disabled: false)
      }

    case .endTime:
      guidedCard(title: "End Time") {
        BlockedProfileEndTimeFields(
          draft: draft,
          disabled: false,
          showsSeparators: true
        )
      }

    case .schedule:
      guidedCard(title: "Schedule") {
        BlockedProfileScheduleFields(
          draft: draft,
          disabled: false,
          showsSeparators: true
        )
      }

    case .breaks:
      guidedCard(title: "Breaks") {
        BlockedProfileBreaksFields(
          draft: draft,
          disabled: false,
          showsSeparators: true
        )
      }

    case .strictSafeguards:
      guidedCard(title: "Session Protection") {
        BlockedProfileStrictSafeguardsFields(
          draft: draft,
          disabled: false,
          showsSeparators: true
        )
      }

    case .review:
      guidedCard(title: "Summary") {
        GuidedProfileReviewContent(draft: draft)
      }
    }
  }

  private func guidedCard<Content: View>(
    title: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 16) {
        content()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 20)
      .padding(.vertical, 18)
      .background(Color(.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
    .padding(.horizontal, 20)
    .padding(.bottom, 28)
  }

  private var stepControls: some View {
    ActionButton(
      title: isLastStep ? String(localized: "Create Profile") : String(localized: "Next"),
      backgroundColor: themeManager.themeColor,
      isDisabled: !canContinue
    ) {
      handlePrimaryAction()
    }
    .padding(.horizontal, 20)
    .padding(.top, 12)
    .padding(.bottom, 16)
  }

  private func handlePrimaryAction() {
    if isLastStep {
      createProfile()
    } else {
      goNext()
    }
  }

  private func goNext() {
    guard currentStepIndex < steps.count - 1 else { return }
    navigationDirection = 1
    withAnimation(stepAnimation) {
      currentStep = steps[currentStepIndex + 1]
    }
  }

  private func goBack() {
    guard currentStepIndex > 0 else { return }
    navigationDirection = -1
    withAnimation(stepAnimation) {
      currentStep = steps[currentStepIndex - 1]
    }
  }

  private func handleBackAction() {
    if isFirstStep {
      onBackFromFirst?() ?? dismiss()
    } else {
      goBack()
    }
  }

  private func createProfile() {
    // A new profile can be started, or scheduled, ahead of the parents'
    // schedule and keep it from starting, so it needs them too.
    if draft.isChildMode {
      parentConfirmationRequest = ParentConfirmationRequest(
        reason: String(localized: "To create a profile")
      ) {
        commitCreate()
      }
      return
    }

    commitCreate()
  }

  private func commitCreate() {
    Task { @MainActor in
      if let problem = await WakeAlarmManager.alarmSetupProblem(for: draft) {
        alertIdentifier = AlertIdentifier(id: .error, errorMessage: problem)
        return
      }

      do {
        _ = try draft.save(existingProfile: nil, in: modelContext)
        dismiss()
      } catch {
        alertIdentifier = AlertIdentifier(id: .error, errorMessage: error.localizedDescription)
      }
    }
  }
}

private struct GuidedProfileReviewContent: View {
  @ObservedObject var draft: BlockedProfileDraft

  var body: some View {
    VStack(spacing: 0) {
      reviewRow(title: String(localized: "Name"), value: draft.name)
      reviewDivider
      reviewRow(
        title: String(localized: "Strategy"), value: draft.selectedStrategy?.name ?? "NFC")
      reviewDivider
      reviewRow(
        title: String(localized: "Apps"),
        value: FamilyActivityUtil.getCountDisplayText(draft.selectedActivity))
      reviewDivider
      reviewRow(title: String(localized: "Domains"), value: domainSummary)
      reviewDivider
      if draft.useEndTime {
        reviewRow(title: String(localized: "End Time"), value: endTimeSummary)
        reviewDivider
      }
      if draft.useSchedule {
        reviewRow(title: String(localized: "Schedule"), value: scheduleSummary)
        reviewDivider
      }
      if draft.useAlarm {
        reviewRow(
          title: String(localized: "Snooze"),
          value: draft.enableSnooze
            ? String(localized: "\(draft.schedule.alarmSnoozeMinutes) minutes")
            : String(localized: "Disabled"))
        reviewDivider
      }
      reviewRow(title: String(localized: "Breaks"), value: breaksSummary)
      reviewDivider
      reviewRow(title: String(localized: "Safeguards"), value: safeguardsSummary)

      if draft.isChildMode {
        reviewDivider
        ChildModeSessionLimitNote()
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 12)
      }
    }
  }

  private func reviewRow(title: String, value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 16) {
      Text(title)
        .font(.body)
        .fontWeight(.medium)
        .foregroundStyle(.primary)
        .frame(width: 118, alignment: .leading)

      Text(value)
        .font(.body)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.trailing)
        .lineLimit(2)
        .minimumScaleFactor(0.85)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .padding(.vertical, 12)
  }

  private var reviewDivider: some View {
    Divider()
  }

  private var endTimeSummary: String {
    guard draft.endsAtTime,
      let date = Calendar.current.date(
        bySettingHour: draft.endHour, minute: draft.endMinute, second: 0, of: Date())
    else { return String(localized: "With your Ctrus") }
    return date.formatted(date: .omitted, time: .shortened)
  }

  private var scheduleSummary: String {
    if draft.useOneTimeAlarm {
      return String(localized: "Once · \(draft.schedule.alarmTimeRangeText)")
    }

    return draft.useAlarm ? draft.schedule.alarmSummaryText : draft.schedule.summaryText
  }

  private var domainSummary: String {
    if draft.domains.isEmpty {
      return String(localized: "No domains selected")
    }

    return draft.domains.count == 1
      ? String(localized: "\(draft.domains.count) domain added")
      : String(localized: "\(draft.domains.count) domains added")
  }

  private var breaksSummary: String {
    if !draft.selectedStrategyAllowsTimedBreaks {
      return String(localized: "Not needed")
    }

    guard draft.enableBreaks else {
      return String(localized: "Disabled")
    }

    if draft.allowMultipleBreaks {
      return String(localized: "\(draft.breakTimeInMinutes) minutes, reusable")
    }

    return String(localized: "\(draft.breakTimeInMinutes) minutes")
  }

  private var safeguardsSummary: String {
    var enabled: [String] = []

    if draft.enableStrictMode {
      enabled.append(String(localized: "App deletion blocked"))
    }

    if draft.enableBlockAppInstallation {
      enabled.append(String(localized: "New app installs blocked"))
    }

    if !draft.enableEmergencyUnblock {
      enabled.append(String(localized: "Emergency unblock disabled"))
    }

    return enabled.isEmpty ? String(localized: "Default") : enabled.joined(separator: ", ")
  }
}

#Preview {
  GuidedBlockedProfileCreationView()
    .environmentObject(NFCWriter())
    .environmentObject(StrategyManager())
    .modelContainer(for: BlockedProfiles.self, inMemory: true)
}
