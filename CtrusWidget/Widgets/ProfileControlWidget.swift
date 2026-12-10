//
//  ProfileControlWidget.swift
//  CtrusWidget
//
//  Created by Ali Waseem on 2025-03-11.
//

import SwiftUI
import WidgetKit

// The Ctrus from the front, as it first appears in the app, on the theme's
// pastel. Tapping it only opens the app. The kind keeps its old name so
// widgets already on the Home Screen and the app's reloads still find it.
struct ProfileControlWidget: Widget {
  let kind: String = "ProfileControlWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: CtrusWidgetProvider()) { _ in
      CtrusWidgetView()
        .containerBackground(for: .widget) {
          ThemeManager.shared.pastelBackground
        }
    }
    .configurationDisplayName("Ctrus")
    .description("Your Ctrus on the Home Screen. Tap it to open the app.")
    .supportedFamilies([.systemSmall])
    .contentMarginsDisabled()
  }
}

struct CtrusWidgetEntry: TimelineEntry {
  let date: Date
}

struct CtrusWidgetProvider: TimelineProvider {
  func placeholder(in context: Context) -> CtrusWidgetEntry {
    CtrusWidgetEntry(date: Date())
  }

  func getSnapshot(in context: Context, completion: @escaping (CtrusWidgetEntry) -> Void) {
    completion(CtrusWidgetEntry(date: Date()))
  }

  // Nothing changes on its own; the app reloads it when the theme changes.
  func getTimeline(in context: Context, completion: @escaping (Timeline<CtrusWidgetEntry>) -> Void)
  {
    completion(Timeline(entries: [CtrusWidgetEntry(date: Date())], policy: .never))
  }
}

struct CtrusWidgetView: View {
  // Rendered from the app's 3D model, facing front with the same shading,
  // one per theme color.
  private var imageName: String {
    "Ctrus3D\(ThemeManager.shared.selectedColorName)"
  }

  var body: some View {
    Image(imageName)
      .resizable()
      .scaledToFit()
      .padding(4)
      .scaleEffect(1.05)
  }
}

#Preview(as: .systemSmall) {
  ProfileControlWidget()
} timeline: {
  CtrusWidgetEntry(date: Date())
}
