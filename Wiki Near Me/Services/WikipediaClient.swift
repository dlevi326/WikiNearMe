//
//  WikipediaClient.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import Foundation
import CoreLocation

/// Abstraction over the Wikipedia APIs so the view model can be driven by a
/// mock in tests and previews instead of hitting the network.
protocol WikipediaProviding: Sendable {
    func fetchGeoSearch(coordinate: CLLocationCoordinate2D, radiusMeters: Int) async throws -> [Article]
    func fetchSummaries(for articles: [Article], maxConcurrent: Int) async -> [Article]
    func fetchPageviews(for titles: [String]) async -> [String: Int]
}

/// API client for Wikipedia MediaWiki and REST APIs
actor WikipediaClient: WikipediaProviding {
    private let baseURL = "https://en.wikipedia.org"
    private let apiPath = "/w/api.php"
    private let restPath = "/api/rest_v1/page/summary"
    private let pageviewsBaseURL = "https://wikimedia.org/api/rest_v1/metrics/pageviews/per-article/en.wikipedia/all-access/all-agents"

    // Wikimedia APIs require a descriptive User-Agent (the REST endpoints 403
    // generic/default agents). One configured session is reused for every call.
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpAdditionalHeaders = [
            "User-Agent": "WikiNearMe/1.0 (https://github.com/dlevi326/WikiNearMe)"
        ]
        return URLSession(configuration: config)
    }()

    // In-memory cache for summaries (per session)
    private var summaryCache: [String: ArticleSummary] = [:]

    // Pageviews cache (24h TTL), persisted to disk so popularity is instant on relaunch.
    private struct CachedViews: Codable {
        let views: Int
        let fetchedAt: Date
    }
    private var pageviewsCache: [String: CachedViews] = [:]
    private let pageviewsCacheURL: URL? = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("pageviews_cache.json")

    init() {
        // Load the persisted pageviews cache. Done inline (not via an isolated
        // helper) because an actor's init runs in a nonisolated context.
        if let url = pageviewsCacheURL,
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: CachedViews].self, from: data) {
            pageviewsCache = decoded
        }
    }

    // MARK: - Data Structures

    struct GeoSearchResult: Codable {
        let pageid: Int
        let title: String
        let lat: Double
        let lon: Double
        let dist: Double?
        let type: String?

        func toArticle() -> Article {
            Article(
                id: String(pageid),
                title: title,
                distanceMeters: dist,
                coordinate: Article.Coordinate(latitude: lat, longitude: lon),
                category: type
            )
        }
    }

    struct ArticleSummary: Codable {
        let title: String
        let extract: String?
        let thumbnail: Thumbnail?
        let content_urls: ContentURLs?
        let type: String?
        let description: String?
        let coordinates: Coordinates?

        struct Thumbnail: Codable {
            let source: String
        }

        struct ContentURLs: Codable {
            let desktop: DesktopURL

            struct DesktopURL: Codable {
                let page: String
            }
        }

        struct Coordinates: Codable {
            let lat: Double
            let lon: Double
        }

        var isDisambiguation: Bool {
            type == "disambiguation" ||
            description?.lowercased().contains("disambiguation") == true
        }
    }

    // MARK: - API Methods

    /// Fetch geotagged pages near a coordinate
    func fetchGeoSearch(
        coordinate: CLLocationCoordinate2D,
        radiusMeters: Int
    ) async throws -> [Article] {
        var components = URLComponents(string: baseURL + apiPath)!
        components.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "list", value: "geosearch"),
            URLQueryItem(name: "gscoord", value: "\(coordinate.latitude)|\(coordinate.longitude)"),
            URLQueryItem(name: "gsradius", value: String(radiusMeters)),
            // 500 is the max geosearch returns for normal clients. Geosearch is
            // nearest-first, so a smaller cap in a dense area never reaches the
            // edge of a large radius — the nearest N fill it. We want every
            // landmark in range, so ask for as many as the API will give.
            URLQueryItem(name: "gslimit", value: "500"),
            URLQueryItem(name: "gsprop", value: "type|name|country|region|globe|dim|dist")
        ]

        guard let url = components.url else {
            throw URLError(.badURL)
        }

        let (data, _) = try await session.data(from: url)

        struct Response: Codable {
            let query: Query?
            let error: MediaWikiError?
            struct Query: Codable {
                let geosearch: [GeoSearchResult]
            }
        }

        let response = try JSONDecoder().decode(Response.self, from: data)
        // MediaWiki error responses carry an `error` object and no `query`, so
        // surface them as a real failure instead of an empty (successful) result.
        if let apiError = response.error {
            throw apiError
        }
        return (response.query?.geosearch ?? []).map { $0.toArticle() }
    }

    /// A MediaWiki API error payload (`{"error":{"code":..,"info":..}}`).
    struct MediaWikiError: Codable, LocalizedError {
        let code: String
        let info: String
        var errorDescription: String? { info }
    }

    /// Fetch summary for an article
    func fetchSummary(for article: Article) async throws -> Article {
        // Check cache
        if let cached = summaryCache[article.title] {
            return mergeArticleWithSummary(article, summary: cached)
        }

        guard let path = encodedTitlePath(article.title),
              let url = URL(string: baseURL + restPath + "/\(path)") else {
            throw URLError(.badURL)
        }

        let (data, _) = try await session.data(from: url)

        let summary = try JSONDecoder().decode(ArticleSummary.self, from: data)

        // Cache it
        summaryCache[article.title] = summary

        return mergeArticleWithSummary(article, summary: summary)
    }

    /// Fetch summaries for multiple articles concurrently, keeping at most
    /// `maxConcurrent` requests in flight via a sliding window.
    func fetchSummaries(for articles: [Article], maxConcurrent: Int = 8) async -> [Article] {
        await withTaskGroup(of: Article?.self) { group in
            var results: [Article] = []
            var iterator = articles.makeIterator()

            // Start initial batch
            var started = 0
            while started < maxConcurrent, let article = iterator.next() {
                group.addTask { try? await self.fetchSummary(for: article) }
                started += 1
            }

            // As each finishes, enqueue the next to keep the window full
            while let result = await group.next() {
                if let article = result {
                    results.append(article)
                }
                if let nextArticle = iterator.next() {
                    group.addTask { try? await self.fetchSummary(for: nextArticle) }
                }
            }

            return results
        }
    }

    // MARK: - Helper

    private func mergeArticleWithSummary(_ article: Article, summary: ArticleSummary) -> Article {
        // Use summary coordinates if the article doesn't already have them
        let finalCoordinate: Article.Coordinate?
        if let articleCoord = article.coordinate {
            finalCoordinate = articleCoord
        } else if let summaryCoord = summary.coordinates {
            finalCoordinate = Article.Coordinate(latitude: summaryCoord.lat, longitude: summaryCoord.lon)
        } else {
            finalCoordinate = nil
        }

        return Article(
            id: article.id,
            title: summary.title,
            distanceMeters: article.distanceMeters,
            extract: summary.extract,
            thumbnailURL: summary.thumbnail.flatMap { URL(string: $0.source) },
            pageURL: summary.content_urls.flatMap { URL(string: $0.desktop.page) },
            coordinate: finalCoordinate,
            category: article.category,
            pageviews: article.pageviews
        )
    }

    /// Encode a title as a single URL path component: spaces -> underscores
    /// (canonical Wikipedia form) and encode "/" so titles like "AC/DC" resolve.
    private func encodedTitlePath(_ title: String) -> String? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove("/")
        return title
            .replacingOccurrences(of: " ", with: "_")
            .addingPercentEncoding(withAllowedCharacters: allowed)
    }

    // MARK: - Pageviews API

    /// Fetch 30-day pageview counts for articles
    func fetchPageviews(for titles: [String]) async -> [String: Int] {
        var results: [String: Int] = [:]
        let cacheExpiryInterval: TimeInterval = 24 * 60 * 60 // 24 hours
        let now = Date()

        // Date range: last 30 days
        let endDate = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        let startDate = Calendar.current.date(byAdding: .day, value: -30, to: endDate)!

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyyMMdd"
        let startDateStr = dateFormatter.string(from: startDate)
        let endDateStr = dateFormatter.string(from: endDate)

        // Serve fresh cache hits without a request; collect the rest to fetch.
        var toFetch: [String] = []
        for title in titles {
            if let cached = pageviewsCache[title],
               now.timeIntervalSince(cached.fetchedAt) < cacheExpiryInterval {
                results[title] = cached.views
            } else {
                toFetch.append(title)
            }
        }

        var didWriteCache = false

        // Sliding window of at most `maxConcurrent` in-flight requests, matching
        // fetchSummaries. Without the result cap a cold dense-area search can
        // need hundreds of pageview lookups, which must not all fire at once;
        // and when a newer refresh cancels this batch, stop enqueuing more.
        let maxConcurrent = 8
        await withTaskGroup(of: (String, Int?).self) { group in
            var iterator = toFetch.makeIterator()

            var started = 0
            while started < maxConcurrent, let title = iterator.next() {
                group.addTask { (title, await self.fetchPageviewsForTitle(title, start: startDateStr, end: endDateStr)) }
                started += 1
            }

            while let (title, views) = await group.next() {
                if let views = views {
                    results[title] = views
                    pageviewsCache[title] = CachedViews(views: views, fetchedAt: now)
                    didWriteCache = true
                }
                if !Task.isCancelled, let nextTitle = iterator.next() {
                    group.addTask { (nextTitle, await self.fetchPageviewsForTitle(nextTitle, start: startDateStr, end: endDateStr)) }
                }
            }
        }

        if didWriteCache {
            savePageviewsCache()
        }

        return results
    }

    private func fetchPageviewsForTitle(_ title: String, start: String, end: String) async -> Int? {
        guard let encodedTitle = encodedTitlePath(title) else { return nil }

        let urlString = "\(pageviewsBaseURL)/\(encodedTitle)/daily/\(start)/\(end)"
        guard let url = URL(string: urlString) else { return nil }

        do {
            let (data, _) = try await session.data(from: url)

            struct PageviewsResponse: Codable {
                let items: [PageviewItem]
                struct PageviewItem: Codable {
                    let views: Int
                }
            }

            let response = try JSONDecoder().decode(PageviewsResponse.self, from: data)
            return response.items.reduce(0) { $0 + $1.views }
        } catch {
            // Silently fail - pageviews are optional
            return nil
        }
    }

    // MARK: - Cache Persistence

    private func savePageviewsCache() {
        guard let url = pageviewsCacheURL,
              let data = try? JSONEncoder().encode(pageviewsCache) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }
}
