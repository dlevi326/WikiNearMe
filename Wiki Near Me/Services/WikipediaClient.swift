//
//  WikipediaClient.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import Foundation
import CoreLocation

/// API client for Wikipedia MediaWiki and REST APIs
actor WikipediaClient {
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

    // In-memory cache for summaries
    private var summaryCache: [String: ArticleSummary] = [:]
    
    // In-memory cache for pageviews (title: (views, fetchedAt))
    private var pageviewsCache: [String: (views: Int, fetchedAt: Date)] = [:]
    
    // MARK: - Data Structures
    
    struct GeoSearchResult: Codable {
        let pageid: Int
        let title: String
        let lat: Double
        let lon: Double
        let dist: Double?
        
        func toArticle() -> Article {
            Article(
                id: String(pageid),
                title: title,
                distanceMeters: dist,
                coordinate: Article.Coordinate(latitude: lat, longitude: lon),
                source: .geosearch
            )
        }
    }
    
    struct NearCoordSearchResult: Codable {
        let pageid: Int
        let title: String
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
            URLQueryItem(name: "gslimit", value: "100"),
            URLQueryItem(name: "gsprop", value: "type|name|country|region|globe|dim|dist")
        ]
        
        guard let url = components.url else {
            throw URLError(.badURL)
        }
        
        let (data, _) = try await session.data(from: url)

        struct Response: Codable {
            let query: Query?
            struct Query: Codable {
                let geosearch: [GeoSearchResult]
            }
        }

        let response = try JSONDecoder().decode(Response.self, from: data)
        return (response.query?.geosearch ?? []).map { $0.toArticle() }
    }
    
    /// Fetch pages near coordinate using search
    /// NOTE: nearcoord search may have limited availability. Falls back gracefully.
    func fetchNearCoordSearch(
        coordinate: CLLocationCoordinate2D,
        radiusMeters: Int
    ) async throws -> [Article] {
        var components = URLComponents(string: baseURL + apiPath)!
        components.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "list", value: "search"),
            URLQueryItem(name: "srnamespace", value: "0"),
            URLQueryItem(name: "srlimit", value: "100"),
            URLQueryItem(name: "srsearch", value: "nearcoord:\(coordinate.latitude),\(coordinate.longitude),\(radiusMeters)")
        ]
        
        guard let url = components.url else {
            throw URLError(.badURL)
        }
        
        let (data, _) = try await session.data(from: url)

        struct Response: Codable {
            let query: Query?
            struct Query: Codable {
                let search: [NearCoordSearchResult]
            }
        }
        
        do {
            let response = try JSONDecoder().decode(Response.self, from: data)
            guard let results = response.query?.search else { return [] }
            
            return results.map { result in
                Article(
                    id: String(result.pageid),
                    title: result.title,
                    source: .nearcoord
                )
            }
        } catch {
            // nearcoord search may not be available - return empty gracefully
            return []
        }
    }
    
    /// Fetch summary for an article
    func fetchSummary(for article: Article) async throws -> Article {
        // Check cache
        if let cached = summaryCache[article.title] {
            return mergeArticleWithSummary(article, summary: cached)
        }

        // Encode as a single path component: spaces -> underscores (canonical
        // Wikipedia form) and encode "/" so titles like "AC/DC" don't break the path.
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove("/")
        guard let normalizedTitle = article.title
            .replacingOccurrences(of: " ", with: "_")
            .addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: baseURL + restPath + "/\(normalizedTitle)") else {
            throw URLError(.badURL)
        }

        let (data, _) = try await session.data(from: url)
        
        let summary = try JSONDecoder().decode(ArticleSummary.self, from: data)
        
        // Cache it
        summaryCache[article.title] = summary
        
        return mergeArticleWithSummary(article, summary: summary)
    }
    
    /// Fetch summaries for multiple articles concurrently (with limit)
    func fetchSummaries(for articles: [Article], maxConcurrent: Int = 8) async -> [Article] {
        await withTaskGroup(of: Article?.self) { group in
            var results: [Article] = []
            var iterator = articles.makeIterator()
            var inFlight = 0
            
            // Start initial batch
            while inFlight < maxConcurrent, let article = iterator.next() {
                group.addTask {
                    try? await self.fetchSummary(for: article)
                }
                inFlight += 1
            }
            
            // Process results and add more tasks
            while let result = await group.next() {
                if let article = result {
                    results.append(article)
                }
                
                // Add next task
                if let nextArticle = iterator.next() {
                    group.addTask {
                        try? await self.fetchSummary(for: nextArticle)
                    }
                } else {
                    inFlight -= 1
                }
            }
            
            return results
        }
    }
    
    // MARK: - Helper
    
    private func mergeArticleWithSummary(_ article: Article, summary: ArticleSummary) -> Article {
        // Use summary coordinates if article doesn't have them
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
            source: article.source,
            pageviews: article.pageviews
        )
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
        
        await withTaskGroup(of: (String, Int?).self) { group in
            for title in titles {
                // Check cache first
                if let cached = pageviewsCache[title],
                   now.timeIntervalSince(cached.fetchedAt) < cacheExpiryInterval {
                    results[title] = cached.views
                    continue
                }
                
                // Fetch from API
                group.addTask {
                    let views = await self.fetchPageviewsForTitle(title, start: startDateStr, end: endDateStr)
                    return (title, views)
                }
            }
            
            // Collect results
            for await (title, views) in group {
                if let views = views {
                    results[title] = views
                    // Cache the result
                    pageviewsCache[title] = (views: views, fetchedAt: now)
                }
            }
        }
        
        return results
    }
    
    private func fetchPageviewsForTitle(_ title: String, start: String, end: String) async -> Int? {
        // The pageviews API keys articles by their canonical underscore title;
        // encode "/" too so slashed titles resolve.
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove("/")
        guard let encodedTitle = title
            .replacingOccurrences(of: " ", with: "_")
            .addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }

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
            // Sum up all daily views
            let totalViews = response.items.reduce(0) { $0 + $1.views }
            return totalViews
        } catch {
            // Silently fail - pageviews are optional
            return nil
        }
    }
}
