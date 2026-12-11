import FamilyControls
import SwiftUI

struct BlockedProfileAppSelector: View {
  @EnvironmentObject var themeManager: ThemeManager

  var selection: FamilyActivitySelection
  var buttonAction: () -> Void
  var allowMode: Bool = false
  var disabled: Bool = false
  var disabledText: String?

  private var title: String {
    return allowMode ? "Allowed" : "Blocked"
  }

  private var catAndAppCount: Int {
    return FamilyActivityUtil.countSelectedActivities(selection, allowMode: allowMode)
  }

  private var shouldShowWarning: Bool {
    return FamilyActivityUtil.shouldShowAllowModeWarning(selection, allowMode: allowMode)
  }

  private var buttonText: String {
    return allowMode
      ? String(localized: "Select Apps to Allow")
      : String(localized: "Select Apps to Restrict")
  }

  // One row, so a form doesn't put a separator between the button and its count.
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Button(action: buttonAction) {
        HStack {
          Text(buttonText)
            .foregroundStyle(themeManager.themeColor)
          Spacer()
          Image(systemName: "chevron.right")
            .foregroundStyle(.gray)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(disabled)

      if let disabledText = disabledText, disabled {
        Text(disabledText)
          .foregroundStyle(.red)
          .font(.caption)
      } else if catAndAppCount == 0 {
        Text("No apps selected")
          .font(.footnote)
          .foregroundStyle(.gray)
      } else {
        Text("\(catAndAppCount) items selected")
          .font(.footnote)
          .foregroundStyle(.gray)

        if shouldShowWarning {
          Text("Selected categories expand to individual apps. Apple's 50 app limit applies.")
            .font(.caption)
            .foregroundColor(.orange)
            .padding(.top, 4)
        }
      }
    }
  }
}

#Preview {
  BlockedProfileAppSelector(
    selection: FamilyActivitySelection(),
    buttonAction: {},
    disabled: true,
    disabledText: "Disable the current session to edit apps for blocking"
  )

  BlockedProfileAppSelector(
    selection: FamilyActivitySelection(),
    buttonAction: {},
    allowMode: true,
    disabled: true,
    disabledText: "Disable the current session to edit apps for blocking"
  )
}
