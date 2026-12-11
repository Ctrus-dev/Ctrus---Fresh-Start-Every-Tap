import SwiftUI

struct BlockedProfileDomainSelector: View {
  @EnvironmentObject var themeManager: ThemeManager

  var domains: [String]
  var buttonAction: () -> Void
  var allowMode: Bool = false
  var disabled: Bool = false
  var disabledText: String?

  private var title: String {
    return allowMode ? "Allowed" : "Blocked"
  }

  private var domainCount: Int {
    return domains.count
  }

  private var buttonText: String {
    return allowMode
      ? String(localized: "Select Domains to Allow")
      : String(localized: "Select Domains to Restrict")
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
      } else if domainCount == 0 {
        Text("No domains selected")
          .font(.footnote)
          .foregroundStyle(.gray)
      } else {
        Text(
          domainCount == 1
            ? "\(domainCount) domain selected"
            : "\(domainCount) domains selected"
        )
        .font(.footnote)
        .foregroundStyle(.gray)
      }
    }
  }
}

#Preview {
  VStack(spacing: 20) {
    BlockedProfileDomainSelector(
      domains: ["example.com", "test.org"],
      buttonAction: {}
    )

    BlockedProfileDomainSelector(
      domains: [],
      buttonAction: {},
      allowMode: true
    )

    BlockedProfileDomainSelector(
      domains: ["example.com"],
      buttonAction: {},
      disabled: true,
      disabledText: "Disable the current session to edit domains"
    )
  }
  .padding()
}
