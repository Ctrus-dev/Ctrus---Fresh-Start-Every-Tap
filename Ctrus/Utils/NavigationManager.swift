import SwiftUI

class NavigationManager: ObservableObject {
  @Published var link: URL? = nil

  @Published var navigateToProfileId: String? = nil

  func handleLink(_ url: URL) {
    let components = URLComponents(url: url, resolvingAgainstBaseURL: true)
    guard let path = components?.path else { return }

    let parts = path.split(separator: "/")
    if let basePath = parts[safe: 0], let profileId = parts[safe: 1] {
      switch String(basePath) {
      // `profile/<id>` used to start or stop that profile's session straight
      // away; sessions only start in the app now, with the Ctrus.
      case "navigate":
        self.navigateToProfileId = String(profileId)
        self.link = url
      default:
        break
      }
    }
  }

  func clearNavigation() {
    link = nil
    navigateToProfileId = nil
  }
}
