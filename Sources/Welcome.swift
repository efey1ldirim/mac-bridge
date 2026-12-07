import SwiftUI
import AppKit

/// The welcome screen shown the first time MacBridge opens, in the style of Apple's own apps:
/// the app icon, a title, three short points, and one Continue button. Help ▸ Welcome to MacBridge shows it again.
struct WelcomeView: View {
    let onContinue: () -> Void

    private struct Point: Identifiable {
        let symbol: String
        let title: String
        let detail: String
        var id: String { symbol }
    }

    private let points = [
        Point(symbol: "app.connected.to.app.below.fill",
              title: String(localized: "Connect your apps to Claude"),
              detail: String(localized: "Notes, Calendar, Reminders, Messages, Mail and more. Claude works with them without using your screen.")),
        Point(symbol: "hand.raised.fill",
              title: String(localized: "Manage reading and writing separately"),
              detail: String(localized: "In each app, you decide what Claude can see and what it can change.")),
        Point(symbol: "lock.fill",
              title: String(localized: "Everything stays on this Mac"),
              detail: String(localized: "No data is sent anywhere, and Claude can't delete anything.")),
    ]

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
                .padding(.bottom, 14)

            Text("Welcome to MacBridge")
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 34)

            VStack(alignment: .leading, spacing: 26) {
                ForEach(points) { point in
                    HStack(alignment: .top, spacing: 18) {
                        Image(systemName: point.symbol)
                            .font(.system(size: 30, weight: .regular))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 44)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(point.title)
                                .font(.headline)
                            Text(point.detail)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: 400, alignment: .leading)

            Spacer(minLength: 36)

            Button(action: onContinue) {
                Text("Continue")
                    .frame(maxWidth: 260)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 48)
        .padding(.top, 44)
        .padding(.bottom, 32)
        .frame(width: 540, height: 560)
    }
}
