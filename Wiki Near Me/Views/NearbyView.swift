//
//  NearbyView.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import SwiftUI

/// Main view for discovering nearby Wikipedia articles
struct NearbyView: View {
    @Environment(LocationManager.self) private var locationManager
    @Bindable var viewModel: NearbyViewModel

    @State private var viewMode: ViewMode = .list
    @State private var searchText = ""
    @State private var showFilters = false

    enum ViewMode {
        case list, map
    }

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundGradient

                VStack(spacing: 0) {
                    // Demo location banner
                    if locationManager.isUsingDemoLocation {
                        DemoLocationBanner(locationManager: locationManager)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    contentView
                }
            }
            .navigationTitle("NearbyWiki")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search a place")
            .onChange(of: searchText) { _, newValue in
                viewModel.fetchLocationSuggestions(for: newValue)
            }
            .onSubmit(of: .search) {
                Task { await viewModel.searchLocation(searchText) }
            }
            .searchSuggestions {
                CurrentLocationSuggestion(
                    viewModel: viewModel,
                    locationManager: locationManager,
                    searchText: $searchText
                )
                ForEach(viewModel.locationSuggestions) { suggestion in
                    LocationSuggestionRow(
                        suggestion: suggestion,
                        viewModel: viewModel,
                        searchText: $searchText
                    )
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFilters = true
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("Filters")
                    .accessibilityIdentifier("filtersButton")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            viewMode = viewMode == .list ? .map : .list
                        }
                    } label: {
                        Image(systemName: viewMode == .list ? "map" : "list.bullet")
                    }
                    .accessibilityLabel(viewMode == .list ? "Show map" : "Show list")
                    .accessibilityIdentifier("viewModeToggle")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await viewModel.refreshArticles() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(viewModel.isLoading ? 360 : 0))
                            .animation(
                                viewModel.isLoading ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                                value: viewModel.isLoading
                            )
                    }
                    .disabled(viewModel.isLoading)
                    .accessibilityLabel("Refresh")
                    .accessibilityIdentifier("refreshButton")
                }
            }
            .sheet(isPresented: $showFilters) {
                // The popularity filter only affects the list, so hide it in Map
                // mode (#13) — the radius still applies there since it changes
                // what's fetched.
                FiltersSheet(viewModel: viewModel, showPopularityFilter: viewMode == .list)
                    .presentationDetents([.height(300), .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: Binding(
                get: { viewModel.selectedArticle != nil && viewMode == .list },
                set: { if !$0 { viewModel.clearSelection() } }
            )) {
                if let article = viewModel.selectedArticle {
                    NavigationStack {
                        ArticleDetailView(article: article)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") {
                                        viewModel.clearSelection()
                                    }
                                }
                            }
                    }
                }
            }
            .task {
                // Initial load
                if viewModel.currentCoordinate == nil {
                    if let location = await locationManager.fetchLocation() {
                        viewModel.currentCoordinate = location
                        await viewModel.refreshArticles()
                    }
                }
            }
        }
    }

    // MARK: - Subviews

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [Color(.systemBackground), Color(.systemGroupedBackground)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    private var contentView: some View {
        ZStack {
            // Keep the map mounted in map mode (so camera state and "Search this
            // area" survive refreshes and empty results), and keep the list
            // mounted whenever we already have content (so a refresh doesn't blank it).
            if viewMode == .map || !viewModel.articles.isEmpty {
                articlesView
            }

            // Loading / error / empty only take over the screen when there's
            // nothing to show underneath them.
            if viewModel.isLoading && viewModel.articles.isEmpty {
                loadingView
            } else if let error = viewModel.error, viewModel.articles.isEmpty {
                errorView(error: error.message)
            } else if viewModel.articles.isEmpty && viewMode == .list {
                emptyView
            }
        }
        .animation(.easeInOut(duration: 0.3), value: viewModel.isLoading)
        .animation(.easeInOut(duration: 0.3), value: viewModel.articles.isEmpty)
        .animation(.easeInOut(duration: 0.2), value: viewMode)
    }

    private var loadingView: some View {
        VStack(spacing: 20) {
            ProgressView()
                .scaleEffect(1.2)
                .tint(.blue)
            Text("Discovering nearby articles...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }

    private func errorView(error: String) -> some View {
        ContentUnavailableView {
            Label("Error", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        } description: {
            Text(error)
                .multilineTextAlignment(.center)
        } actions: {
            Button("Retry") {
                Task {
                    await viewModel.refreshArticles()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
        }
        .transition(.opacity)
    }

    private var emptyView: some View {
        ContentUnavailableView(
            "No Articles Found",
            systemImage: "doc.text.magnifyingglass",
            description: Text("Try increasing the search radius or searching a different location")
        )
        .transition(.opacity)
    }

    private var articlesView: some View {
        Group {
            switch viewMode {
            case .list:
                VStack(spacing: 0) {
                    // The popularity filter trims the list but not the map, so
                    // surface it here — otherwise the list looks mysteriously
                    // shorter than the map with no explanation.
                    if viewModel.isPopularityFilterHiding {
                        PopularityFilterBanner(
                            shown: viewModel.articles.count,
                            total: viewModel.curatedArticles.count,
                            onShowAll: { viewModel.minPopularity = 0 }
                        )
                    }
                    ArticleListView(
                        articles: viewModel.articles,
                        selectedArticle: $viewModel.selectedArticle,
                        onRefresh: { await viewModel.refreshArticles() }
                    )
                }
                .transition(.opacity)
            case .map:
                ArticleMapView(viewModel: viewModel)
                    .transition(.opacity)
            }
        }
    }
}

// MARK: - Search Suggestions

/// Pinned "use my current location" row shown at the top of the search
/// suggestions. Lives in its own view so it can read `dismissSearch`, which is
/// only valid for descendants of the `.searchable` view.
private struct CurrentLocationSuggestion: View {
    let viewModel: NearbyViewModel
    let locationManager: LocationManager
    @Binding var searchText: String
    @Environment(\.dismissSearch) private var dismissSearch

    var body: some View {
        Button {
            searchText = ""
            dismissSearch()
            Task { await viewModel.useCurrentLocation(from: locationManager) }
        } label: {
            Label("Use my current location", systemImage: "location.fill")
                .foregroundStyle(.blue)
        }
        .accessibilityIdentifier("useCurrentLocationButton")
    }
}

/// A single MapKit autocomplete result rendered as a search suggestion.
private struct LocationSuggestionRow: View {
    let suggestion: LocationSuggestion
    let viewModel: NearbyViewModel
    @Binding var searchText: String
    @Environment(\.dismissSearch) private var dismissSearch

    var body: some View {
        Button {
            // dismissSearch() clears the bound text, so re-apply the chosen
            // place name afterward — the field should keep identifying (and stay
            // editable for) the active location, Maps-style.
            dismissSearch()
            Task { @MainActor in
                searchText = suggestion.title
                await viewModel.selectLocationSuggestion(suggestion)
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "mappin.circle.fill")
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(suggestion.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !suggestion.subtitle.isEmpty {
                        Text(suggestion.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }
}

// MARK: - Filters Sheet

/// Radius + sort controls, pulled out of the main screen so the scrolling list
/// stays the primary surface. Revealed on demand from the toolbar.
private struct FiltersSheet: View {
    @Bindable var viewModel: NearbyViewModel
    let showPopularityFilter: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            // Scrollable so the controls stay reachable at accessibility Dynamic
            // Type sizes, where the content outgrows the compact detent.
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Search Radius")
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Spacer()
                            Text(String(format: "%.1f mi", viewModel.radiusMiles))
                                .font(.subheadline)
                                .foregroundStyle(.blue)
                                .fontWeight(.semibold)
                        }

                        Slider(
                            value: Binding(
                                get: { viewModel.radiusMiles },
                                set: { viewModel.setRadiusMiles($0) }
                            ),
                            in: 0.1...5.0,
                            step: 0.1,
                            onEditingChanged: { editing in
                                // Refresh only when the drag ends, not on every tick.
                                if !editing {
                                    Task { await viewModel.refreshArticles() }
                                }
                            }
                        )
                        .tint(.blue)
                        .accessibilityIdentifier("radiusSlider")
                    }

                    if showPopularityFilter {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Minimum Popularity")
                                .font(.subheadline)
                                .fontWeight(.medium)

                            Slider(value: $viewModel.minPopularity, in: 0...1, step: 0.05)
                                .tint(.blue)
                                .accessibilityIdentifier("popularityFilterSlider")
                                .accessibilityLabel("Minimum popularity: show all to only popular")

                            HStack {
                                Text("Show all")
                                Spacer()
                                Text("Only popular")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Banner shown when using demo location
struct DemoLocationBanner: View {
    let locationManager: LocationManager

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 16))

            Text("Using demo city (NYC). Enable location in Settings to use your location.")
                .font(.caption)
                .foregroundStyle(.primary)

            Spacer()

            Button("Settings") {
                locationManager.openSettings()
            }
            .font(.caption)
            .fontWeight(.medium)
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(
                colors: [Color.orange.opacity(0.15), Color.orange.opacity(0.08)],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(.orange.opacity(0.2)),
            alignment: .bottom
        )
    }
}

/// Shown above the list when the popularity filter is hiding articles, so the
/// shorter list (vs. the full map) is explained and one tap restores it.
struct PopularityFilterBanner: View {
    let shown: Int
    let total: Int
    let onShowAll: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .foregroundStyle(.blue)
                .font(.system(size: 15))

            Text("Showing \(shown) of \(total) · popularity filter on")
                .font(.caption)
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            Button("Show all", action: onShowAll)
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
                .accessibilityIdentifier("showAllButton")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.blue.opacity(0.08))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(.blue.opacity(0.15)),
            alignment: .bottom
        )
    }
}

#Preview {
    NearbyView(viewModel: NearbyViewModel())
        .environment(LocationManager())
        .modelContainer(for: Bookmark.self, inMemory: true)
}
