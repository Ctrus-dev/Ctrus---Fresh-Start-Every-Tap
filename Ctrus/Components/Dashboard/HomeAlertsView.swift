import SwiftUI

struct HomeAlertsView: View {
  let alerts: [HomeAlert]
  let onAlertTapped: (HomeAlert) -> Void
  // Child mode's attempt log, always the first pill: the parents fix things
  // from there.
  var tamperTitle: String? = nil
  var onTamperTapped: () -> Void = {}

  var body: some View {
    if !alerts.isEmpty || tamperTitle != nil {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          if let tamperTitle {
            Button(action: onTamperTapped) {
              HomeAlertPill(iconName: "exclamationmark.shield.fill", title: tamperTitle)
            }
            .buttonStyle(.plain)
          }

          ForEach(alerts) { alert in
            Button {
              onAlertTapped(alert)
            } label: {
              HomeAlertPill(iconName: alert.iconName, title: alert.title)
                .accessibilityHint(alert.message)
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
  }
}

private struct HomeAlertPill: View {
  let iconName: String
  let title: String

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: iconName)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.white)

      Text(title)
        .font(.footnote)
        .fontWeight(.semibold)
        .foregroundStyle(.white)
        .lineLimit(1)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background(
      Color.red.opacity(0.85),
      in: Capsule()
    )
    .accessibilityLabel(title)
  }
}

struct HomeAlertDetailView: View {
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject var themeManager: ThemeManager

  let alert: HomeAlert
  let disabledReason: String?
  let onPrimaryAction: () -> Void

  private var canRunPrimaryAction: Bool { disabledReason == nil }

  var body: some View {
    NavigationStack {
      // The text scrolls and the button stays pinned, so the button is never
      // cut off at the medium detent, however long the message runs.
      ScrollView {
        VStack(spacing: 22) {
          Image(systemName: alert.iconName)
            .font(.system(size: 50, weight: .semibold))
            .foregroundStyle(.red)
            .frame(width: 104, height: 104)

          VStack(spacing: 10) {
            Text(alert.title)
              .font(.title2.weight(.bold))
              .foregroundStyle(.primary)
              .multilineTextAlignment(.center)

            Text(alert.detailMessage)
              .font(.body)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.horizontal, 12)
        }
        .padding()
        .padding(.top, 8)
      }
      .scrollBounceBehavior(.basedOnSize)
      .safeAreaInset(edge: .bottom) {
        VStack(spacing: 12) {
          if let disabledReason {
            Label(disabledReason, systemImage: "lock.fill")
              .font(.footnote)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
              .frame(maxWidth: .infinity)
          }

          ActionButton(
            title: alert.primaryActionTitle,
            backgroundColor: themeManager.themeColor,
            isDisabled: !canRunPrimaryAction,
            action: runPrimaryAction
          )
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
      }
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
          }
          .accessibilityLabel("Cancel")
        }
      }
    }
  }

  private func runPrimaryAction() {
    onPrimaryAction()
    dismiss()
  }
}

#Preview {
  HomeAlertsView(
    alerts: [
      HomeAlert(
        type: .screenTimeAccess,
        title: "Screen Time access needed",
        message: "Blocking is paused until access is restored.",
        detailMessage:
          "Ctrus needs Screen Time access to block apps and websites. Grant access again to restore blocking.",
        primaryActionTitle: "Allow Screen Time Access",
        iconName: "exclamationmark.shield.fill"
      )
    ],
    onAlertTapped: { _ in }
  )
  .padding()
  .environmentObject(ThemeManager.shared)
}
