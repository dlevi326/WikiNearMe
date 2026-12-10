//
//  NearbyViewModel.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import Foundation
import CoreLocation
import MapKit
import Observation

/// Typed errors surfaced to the UI so it can react differently per case.
enum NearbyError: Error, Equatable {
    case noLocation
    case network(String)
    case locationUnavailable
    case geocodingFailed

    var message: String {
        switch self {
        case .noLocation: return "No location available yet."
        case .network(let detail): return "Couldn't load nearby articles.\n\(detail)"
        case .locationUnavailable: return "Couldn't get your current location."
        case .geocodingFailed: return "Couldn't find that place."
        }
    }
}

/// ViewModel managing nearby article discovery and state
@MainActor
@Observable
class NearbyViewModel: NSObject, MKLocalSearchCompleterDelegate {
    // State
    // `articles` is the displayed list: always nearest-first, with the
    // popularity filter applied. `curatedArticles` is the unfiltered superset we
    // derive it from — kept around so lowering the slider can bring pages back
    // (filtering is destructive; we can't recover hidden items from `articles`).
    // The map pins `curatedArticles`, not `articles`: the popularity filter is a
    // list-only control (hidden in Map mode), so it must not strip map pins.
    var articles: [Article] = []
    var curatedArticles: [Article] = []
    var selectedArticle: Article?
    var isLoading = false
    var error: NearbyError?

    // Minimum-popularity filter, 0...1. Ordering is always nearest-first; this
    // only hides the least-popular pages. 0 = show everything (the default);
    // higher drops more obscure pages. Persisted across launches.
    // `.double(forKey:)` returns 0 for an unset key, which is exactly our default.
    var minPopularity: Double = UserDefaults.standard.double(forKey: "minPopularity") {
        didSet {
            UserDefaults.standard.set(minPopularity, forKey: "minPopularity")
            // Re-apply the filter live as the slider moves — cheap in-memory work.
            articles = applyPopularityFilter(curatedArticles)
        }
    }

    // Location state
    var currentCoordinate: CLLocationCoordinate2D?
    var radiusMeters: Int = 805 // 0.5 miles default
    var searchQuery = ""
    var locationSuggestions: [LocationSuggestion] = []

    // Services
    private let provider: WikipediaProviding
    private let geocoder = CLGeocoder()
    private let searchCompleter = MKLocalSearchCompleter()

    // In-flight refresh, so a new search/radius change cancels the previous one.
    private var refreshTask: Task<Void, Never>?

    // Background pageview enrichment, cancelled when a newer refresh supersedes
    // it so stale batches don't pile their lookups on top of the current search.
    private var pageviewsTask: Task<Void, Never>?

    init(provider: WikipediaProviding = WikipediaClient()) {
        self.provider = provider
        super.init()
        searchCompleter.delegate = self
        searchCompleter.resultTypes = [.address, .pointOfInterest]
    }

    // Computed
    var radiusMiles: Double {
        Double(radiusMeters) / 1609.34
    }

    func setRadiusMiles(_ miles: Double) {
        let meters = miles * 1609.34
        radiusMeters = max(10, Int(meters))
    }

    /// True when the popularity filter is actually hiding articles from the
    /// list. The map ignores this filter, so without surfacing it the list looks
    /// mysteriously shorter than the map.
    var isPopularityFilterHiding: Bool {
        minPopularity > 0 && articles.count < curatedArticles.count
    }

    // MARK: - Refresh Articles

    /// Refresh the nearby list. Cancels any in-flight refresh first, so rapid
    /// location/radius changes don't race to set `articles`. Awaitable so
    /// pull-to-refresh can show its spinner until the work actually finishes.
    func refreshArticles() async {
        refreshTask?.cancel()
        let task = Task { await performRefresh() }
        refreshTask = task
        await task.value
    }

    private func performRefresh() async {
        guard let coordinate = currentCoordinate else {
            error = .noLocation
            return
        }

        isLoading = true
        error = nil

        do {
            let geoResults = try await provider.fetchGeoSearch(
                coordinate: coordinate,
                radiusMeters: radiusMeters
            )
            try Task.checkCancellation()

            // geosearch already returns distance, so filter to the radius and
            // sort nearest-first. No type filter: every geotagged page in range
            // is a candidate. No cap: a larger radius should surface everything
            // in range (the whole point of the slider), so we enrich them all.
            // In a dense area over a wide radius this can be a few hundred
            // summary fetches — the accepted cost of the radius actually mattering.
            let candidates = geoResults
                .filter { ($0.distanceMeters ?? .infinity) <= Double(radiusMeters) }
                .sorted { ($0.distanceMeters ?? .infinity) < ($1.distanceMeters ?? .infinity) }

            let enriched = await provider.fetchSummaries(for: candidates, maxConcurrent: 8)
            try Task.checkCancellation()

            curatedArticles = curateArticles(enriched)
            articles = applyPopularityFilter(curatedArticles)
            isLoading = false

            fetchPageviewsInBackground(for: curatedArticles.map { $0.title })
        } catch {
            // A newer refresh superseded this one (cancellation surfaces either
            // as CancellationError or URLError.cancelled) — leave state alone.
            if Task.isCancelled { return }
            self.error = .network(error.localizedDescription)
            isLoading = false
        }
    }

    private func fetchPageviewsInBackground(for titles: [String]) {
        pageviewsTask?.cancel()
        pageviewsTask = Task { [weak self] in
            guard let self else { return }
            let pageviews = await self.provider.fetchPageviews(for: titles)
            if Task.isCancelled { return }
            self.applyPageviews(pageviews)
        }
    }

    private func applyPageviews(_ data: [String: Int]) {
        guard !data.isEmpty else { return }
        curatedArticles = curatedArticles.map { article in
            var updated = article
            if let views = data[article.title] {
                updated.pageviews = views
            }
            return updated
        }
        // Pageviews are the real popularity signal (the filter used a fallback
        // proxy until now), so re-apply the filter once they land — but only if
        // the filter is actually active.
        if minPopularity > 0 {
            articles = applyPopularityFilter(curatedArticles)
        } else {
            articles = curatedArticles
        }
    }

    // MARK: - Curation

    private func curateArticles(_ articles: [Article]) -> [Article] {
        let filtered = articles.filter { $0.meetsCurationCriteria }
        // Ordering is always nearest-first; the popularity slider only filters.
        // No display cap: everything in the radius that survives curation shows.
        return filtered.sorted { ($0.distanceMeters ?? .infinity) < ($1.distanceMeters ?? .infinity) }
    }

    /// The maximum share of the list the filter may hide at the top of the
    /// slider, so "Only popular" still leaves a usable list rather than collapsing
    /// it to a single pin.
    private let maxFilterDropFraction = 0.8

    /// Hide the least-popular pages according to `minPopularity`, preserving the
    /// incoming (nearest-first) order among the survivors.
    ///
    /// The threshold is relative — it drops a fraction of *this* result set by
    /// popularity rank, not an absolute pageview count. Pageviews are heavily
    /// skewed and vary wildly by area (a quiet neighborhood's top page may have
    /// few views), so a fixed number would hide everything in some places and
    /// nothing in others; a rank-based cut adapts to whatever is nearby.
    private func applyPopularityFilter(_ articles: [Article]) -> [Article] {
        guard minPopularity > 0, articles.count > 1 else { return articles }

        let dropFraction = minPopularity * maxFilterDropFraction
        let keepCount = max(1, Int((Double(articles.count) * (1 - dropFraction)).rounded()))

        // IDs of the most-popular `keepCount` pages, then filter the original
        // list down to those — keeping its nearest-first order.
        let keptIDs = Set(
            articles
                .sorted { $0.popularityScore > $1.popularityScore }
                .prefix(keepCount)
                .map { $0.id }
        )
        return articles.filter { keptIDs.contains($0.id) }
    }

    // MARK: - Location Search

    /// Fetch location suggestions for autocomplete
    func fetchLocationSuggestions(for query: String) {
        guard !query.isEmpty else {
            locationSuggestions = []
            searchCompleter.cancel()
            return
        }
        searchCompleter.queryFragment = query
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        Task { @MainActor in
            locationSuggestions = completer.results.prefix(8).map { result in
                LocationSuggestion(
                    title: result.title,
                    subtitle: result.subtitle,
                    completion: result
                )
            }
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in
            locationSuggestions = []
        }
    }

    /// Select a location from suggestions
    func selectLocationSuggestion(_ suggestion: LocationSuggestion) async {
        guard let completion = suggestion.completion else { return }

        let searchRequest = MKLocalSearch.Request(completion: completion)
        let search = MKLocalSearch(request: searchRequest)

        do {
            let response = try await search.start()
            if let mapItem = response.mapItems.first {
                currentCoordinate = mapItem.placemark.coordinate
                searchQuery = suggestion.title
                locationSuggestions = []
                await refreshArticles()
            }
        } catch {
            self.error = .geocodingFailed
        }
    }

    func searchLocation(_ query: String) async {
        guard !query.isEmpty else { return }

        isLoading = true
        error = nil

        do {
            let placemarks = try await geocoder.geocodeAddressString(query)
            guard let location = placemarks.first?.location?.coordinate else {
                error = .geocodingFailed
                isLoading = false
                return
            }
            currentCoordinate = location
            searchQuery = placemarks.first?.name ?? query
            await refreshArticles()
        } catch {
            self.error = .geocodingFailed
            isLoading = false
        }
    }

    func useCurrentLocation(from locationManager: LocationManager) async {
        searchQuery = ""
        locationSuggestions = []

        if let location = await locationManager.fetchLocation() {
            currentCoordinate = location
            await refreshArticles()
        } else {
            error = .locationUnavailable
        }
    }

    /// Re-run the search centered on an arbitrary coordinate (e.g. the map center).
    func searchArea(center: CLLocationCoordinate2D) async {
        currentCoordinate = center
        searchQuery = ""
        locationSuggestions = []
        await refreshArticles()
    }

    // MARK: - Article Selection

    func selectArticle(_ article: Article) {
        selectedArticle = article
    }

    func clearSelection() {
        selectedArticle = nil
    }
}

// MARK: - Location Suggestion

struct LocationSuggestion: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let subtitle: String
    let completion: MKLocalSearchCompletion?

    init(title: String, subtitle: String, completion: MKLocalSearchCompletion?) {
        self.title = title
        self.subtitle = subtitle
        self.completion = completion
    }

    static func == (lhs: LocationSuggestion, rhs: LocationSuggestion) -> Bool {
        lhs.id == rhs.id
    }
}
