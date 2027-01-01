import SwiftUI

extension HomeView {
    struct SearchTrigger: Equatable {
        let text: String
        let revision: Int
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Waits for a pause in typing, then searches; a newer keystroke cancels this task.
    func runSearch() async {
        let query = trimmedSearchText
        guard query.count >= 2 else {
            searchResults = []
            lastSearchedQuery = ""
            isSearching = false
            return
        }
        isSearching = true
        // Typing waits for a pause; a refresh after a delete, edit or undo runs at once.
        if query != lastSearchedQuery {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        let found = await expenseStore.search(query, userId: authSession.userId)
        guard !Task.isCancelled else { return }
        searchResults = found
        lastSearchedQuery = query
        isSearching = false
    }

    private var searchResultsByDay: [(date: Date, expenses: [ExpenseRecord])] {
        let calendar = AppPreferences.calendar
        return Dictionary(grouping: searchResults) { calendar.startOfDay(for: $0.spentAt) }
            .map { (date: $0.key, expenses: $0.value.sorted { $0.createdAt > $1.createdAt }) }
            .sorted { $0.date > $1.date }
    }

    func openSearch() {
        guard !isSearchPresented else { return }
        withAnimation(searchAnimation) { isSearchPresented = true }
    }

    private func closeSearch() {
        isSearchFieldFocused = false
        withAnimation(searchAnimation) { isSearchPresented = false }
        // Clear after the fade-out so the results don't flash to the empty state while leaving.
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !isSearchPresented else { return }
            searchText = ""
            searchResults = []
        }
    }

    /// One curve for both directions, so closing feels like the reverse of opening.
    private var searchAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.3)
    }

    var searchOverlay: some View {
        VStack(spacing: 0) {
            searchBar
                // Grows out of the top bar's search button (top trailing) instead of sliding in from off-screen.
                .transition(.scale(scale: 0.85, anchor: .topTrailing).combined(with: .opacity))
            searchResultsView
        }
        .background(HomeTheme.background.ignoresSafeArea())
        .transition(.opacity)
    }

    private var searchBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(HomeTheme.secondary)
                    TextField("Search expenses", text: $searchText)
                        .font(.body)
                        .tint(HomeTheme.accent)
                        .focused($isSearchFieldFocused)
                        // Tapping the search button means "I want to type", so the keyboard comes up straight away.
                        .task {
                            // Let the open animation start before the keyboard takes over the frame.
                            try? await Task.sleep(for: .milliseconds(120))
                            isSearchFieldFocused = true
                        }
                        .submitLabel(.search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            ClearFieldIcon()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: FieldTileMetrics.searchHeight)
                .background(HomeTheme.surface, in: HomeTheme.cardShape)

                Button("Cancel", action: closeSearch)
                    .font(.body)
                    .foregroundStyle(HomeTheme.text)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
            // Lines up with the results' readable column below it.
            .frame(maxWidth: ReadableContentWidth.standard)
        }
    }

    @ViewBuilder
    private var searchResultsView: some View {
        List {
            ForEach(searchResultsByDay, id: \.date) { section in
                Section {
                    ForEach(section.expenses) { expenseRow($0, inSearch: true) }
                } header: {
                    Text(section.date.formatted(
                        Date.FormatStyle(timeZone: AppPreferences.calendar.timeZone).day().month(.abbreviated).year()
                    ))
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
                    .textCase(nil)
                }
                .listCardRow()
            }
        }
        .listStyle(.insetGrouped)
        .readableContentWidth()
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if trimmedSearchText.count < 2 {
                ContentUnavailableView("Search expenses", systemImage: "magnifyingglass",
                    description: Text("Find an expense by its title, merchant, note or place."))
            } else if searchResults.isEmpty && !isSearching {
                ContentUnavailableView.search(text: trimmedSearchText)
            }
        }
    }
}
