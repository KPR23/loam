import SwiftUI

struct DefaultCurrencySettingsView: View {
    @AppStorage(AppPreferences.defaultCurrencyKey) private var currency = "PLN"

    var body: some View {
        List {
            Section {
                ForEach(AppPreferences.supportedCurrencies, id: \.self) { code in
                    Button {
                        currency = code
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(code)
                                    .foregroundStyle(HomeTheme.text)
                                Text(AppPreferences.currencyName(code))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if currency.uppercased() == code {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityLabel("Selected")
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("New expenses use this currency. Existing expenses keep the currency they were added in; totals convert them at the exchange rate of the day they were spent.")
            }
            .listCardRow()
        }
        .readableContentWidth()
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("Default currency")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TimeZoneSettingsView: View {
    @AppStorage(AppPreferences.timeZoneKey) private var timeZoneIdentifier = ""
    @State private var searchText = ""

    private var identifiers: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = TimeZone.knownTimeZoneIdentifiers.sorted()
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.localizedCaseInsensitiveContains(query)
                || AppPreferences.timeZoneName($0).localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            Section {
                timeZoneRow(identifier: "", title: String(localized: "Device time zone"), subtitle: TimeZone.current.localizedName(for: .standard, locale: .current) ?? TimeZone.current.identifier)
            } footer: {
                Text("Used for calendar dates and recurring expenses.")
            }
            .listCardRow()

            Section("Time zones") {
                ForEach(identifiers, id: \.self) { identifier in
                    timeZoneRow(
                        identifier: identifier,
                        title: AppPreferences.timeZoneName(identifier),
                        subtitle: identifier
                    )
                }
            }
            .listCardRow()
        }
        .readableContentWidth()
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .searchable(text: $searchText, prompt: "Search city or time zone")
        .navigationTitle("Time zone")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func timeZoneRow(identifier: String, title: String, subtitle: String) -> some View {
        Button {
            timeZoneIdentifier = identifier
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(HomeTheme.text)
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Text(utcOffset(for: identifier))
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if timeZoneIdentifier == identifier {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Selected")
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func utcOffset(for identifier: String) -> String {
        let timeZone = identifier.isEmpty ? TimeZone.current : TimeZone(identifier: identifier) ?? .current
        let seconds = timeZone.secondsFromGMT(for: Date())
        let sign = seconds >= 0 ? "+" : "−"
        let absoluteSeconds = abs(seconds)
        return String(format: "UTC%@%02d:%02d", sign, absoluteSeconds / 3_600, (absoluteSeconds % 3_600) / 60)
    }
}
