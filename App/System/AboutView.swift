import SwiftUI

/// About Nib: round close at the top left, the wordmark, a card with `App` and `Version`,
/// then `Useful links` with external-link icons. Nib has no accounts, ads or social links, so there
/// is no social footer. The wordmark is Nib's own, drawn with text.
/// The screen has no links to a source repository (License, User Guide, Source Code, Report an Issue, Release
/// Notes).
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var version: String { Self.versionText }

    /// `0.1.0 (2)`: the short version and the build (also under Settings' last card).
    static var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "0"
        let build = info["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // The lockup is about 41 pt (icon) and 34 pt (word)
                    // tall; it was 68 and 54, which put the App card 60 pt lower.
                    wordmark
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                Section {
                    LabeledContent("App", value: "Betternotes")
                    LabeledContent("Version", value: version)
                        .accessibilityIdentifier("about.version")
                    LabeledContent("License", value: "MPL 2.0")
                }
                Section("Useful links") {
                    link("Privacy Policy", AppLinks.privacyPolicy)
                }
                Section {
                } footer: {
                    Text("Free, open-source handwritten notes for students. Your notebooks stay on your devices in an open format.")
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                }
            }
            .listStyle(.insetGrouped)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetBarCloseButton(identifier: "about.close") { dismiss() }
                }
            }
        }
    }

    /// A rounded square with a nib glyph next to the name.
    private var wordmark: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.98, green: 0.83, blue: 0.35), Color(red: 0.95, green: 0.55, blue: 0.2)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 42, height: 42)
                .overlay(Image(barIcon: "fountainPen", pointSize: 21).foregroundStyle(.white))
            Text("Betternotes")
                .font(.system(size: 40, weight: .semibold, design: .rounded))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Betternotes")
        .accessibilityAddTraits(.isHeader)
    }

    private func link(_ title: String, value: String? = nil, _ url: URL, external: Bool = true) -> some View {
        Button { openURL(url) } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if let value { Text(value).foregroundStyle(.secondary) }
                Image(systemName: external ? "arrow.up.forward.square" : "chevron.right")
                    .foregroundStyle(external ? Color.accentColor : Color.secondary)
                    .font(.system(size: external ? 20 : 14, weight: external ? .regular : .semibold))
            }
            // The link rows are on a 54 pt pitch (were 50.5).
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        // Plain, so the list's tint does not turn the titles blue: titles stay in the
        // primary colour and only the external-link icon is blue.
        .buttonStyle(.plain)
        .accessibilityIdentifier("about.link.\(title)")
        .accessibilityHint(external ? "Opens in the browser" : "")
    }
}
