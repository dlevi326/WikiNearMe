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
    var articles: [Article] = []
    var selectedArticle: Article?
    var isLoading = false
    var error: NearbyError?

    // How strongly popularity pulls against distance in the ranking, 0...1.
    // 0 = pure nearest-first (the default/base ordering), 1 = pure popularity,
    // anywhere between blends the two. Persisted across launches.
    // `.double(forKey:)` returns 0 for an unset key, which is exactly our default.
    var popularityWeight: Double = UserDefaults.standard.double(forKey: "popularityWeight") {
        didSet {
            UserDefaults.standard.set(popularityWeight, forKey: "popularityWeight")
            // Re-rank live as the slider moves — it's an in-memory sort of a
            // small list, so continuous feedback is cheap.
            if !articles.isEmpty {
                articles = sortArticles(articles)
            }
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

    // Fetch summaries for a few more candidates than we display, so curation
    // filtering still leaves a full list.
    private let maxCandidates = 60
    private let displayLimit = 50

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

            // geosearch already returns distance + type, so keep only landmarks,
            // filter to the radius, sort nearest-first, and cap BEFORE enrichment
            // — this avoids fetching summaries for pages we'd only discard, the
            // main cost of a refresh.
            let candidates = geoResults
                .filter { $0.isLandmark }
                .filter { ($0.distanceMeters ?? .infinity) <= Double(radiusMeters) }
                .sorted { ($0.distanceMeters ?? .infinity) < ($1.distanceMeters ?? .infinity) }
                .prefix(maxCandidates)

            let enriched = await provider.fetchSummaries(for: Array(candidates), maxConcurrent: 8)
            try Task.checkCancellation()

            articles = curateArticles(enriched)
            isLoading = false

            fetchPageviewsInBackground(for: articles.map { $0.title })
        } catch {
            // A newer refresh superseded this one (cancellation surfaces either
            // as CancellationError or URLError.cancelled) — leave state alone.
            if Task.isCancelled { return }
            self.error = .network(error.localizedDescription)
            isLoading = false
        }
    }

    private func fetchPageviewsInBackground(for titles: [String]) {
        Task { [weak self] in
            guard let self else { return }
            let pageviews = await self.provider.fetchPageviews(for: titles)
            self.applyPageviews(pageviews)
        }
    }

    private func applyPageviews(_ data: [String: Int]) {
        guard !data.isEmpty else { return }
        articles = articles.map { article in
            var updated = article
            if let views = data[article.title] {
                updated.pageviews = views
            }
            return updated
        }
        // Pageviews are the real popularity signal (the initial sort used a
        // fallback proxy), so re-rank once they land — but only if popularity
        // actually factors into the current ordering.
        if popularityWeight > 0 {
            articles = sortArticles(articles)
        }
    }

    // MARK: - Curation

    private func curateArticles(_ articles: [Article]) -> [Article] {
        let filtered = articles.filter { $0.meetsCurationCriteria }
        let sorted = sortArticles(filtered)
        return Array(sorted.prefix(displayLimit))
    }

    /// Order the list by blending distance and popularity according to
    /// `popularityWeight`. At weight 0 this is a plain nearest-first sort; higher
    /// weights pull more popular pages up.
    private func sortArticles(_ articles: [Article]) -> [Article] {
        // Fast path / base case: pure nearest-first. Also avoids the ranking
        // work below and keeps geosearch's own tie ordering.
        guard popularityWeight > 0, articles.count > 1 else {
            return articles.sorted { ($0.distanceMeters ?? .infinity) < ($1.distanceMeters ?? .infinity) }
        }

        // Rank-normalize each axis to [0, 1] (0 = best) rather than min-max
        // scaling the raw values. Pageviews are heavily skewed — one famous
        // landmark can dwarf everything nearby — so raw scaling would squash the
        // rest together and make the slider feel dead until the very top. Ranks
        // spread the field evenly, so the blend responds smoothly across the slider.
        let denominator = Double(articles.count - 1)

        var distanceRank: [String: Double] = [:]
        for (rank, article) in articles
            .sorted(by: { ($0.distanceMeters ?? .infinity) < ($1.distanceMeters ?? .infinity) })
            .enumerated() {
            distanceRank[article.id] = Double(rank) / denominator
        }

        var popularityRank: [String: Double] = [:]
        for (rank, article) in articles
            .sorted(by: { $0.popularityScore > $1.popularityScore })
            .enumerated() {
            popularityRank[article.id] = Double(rank) / denominator
        }

        let w = popularityWeight
        func cost(_ article: Article) -> Double {
            let d = distanceRank[article.id] ?? 0
            let p = popularityRank[article.id] ?? 0
            return (1 - w) * d + w * p
        }

        return articles.sorted { cost($0) < cost($1) }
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
