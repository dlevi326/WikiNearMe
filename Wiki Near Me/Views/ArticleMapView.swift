//
//  ArticleMapView.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import SwiftUI
import MapKit

/// Map view showing article locations
struct ArticleMapView: View {
    @Bindable var viewModel: NearbyViewModel
    @State private var position: MapCameraPosition = .automatic
    @State private var cameraCenter: CLLocationCoordinate2D?

    // Only articles with coordinates can be pinned. Use the unfiltered curated
    // set, not `articles`: the popularity filter is a list-only control (hidden
    // in Map mode), so it must not hide map pins the user can't restore here.
    private var mappableArticles: [Article] {
        viewModel.curatedArticles.filter { $0.coordinate != nil }
    }

    // Show "Search this area" once the camera has moved well away from the
    // current search center — hides right after a search, reappears on pan.
    private var showSearchArea: Bool {
        guard let center = viewModel.currentCoordinate, let cam = cameraCenter else { return false }
        let from = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let to = CLLocation(latitude: cam.latitude, longitude: cam.longitude)
        return from.distance(from: to) > Double(viewModel.radiusMeters) * 0.5
    }

    var body: some View {
        Map(position: $position, selection: $viewModel.selectedArticle) {
            UserAnnotation()
            // Radius circle, so it's visible how far the current search reaches.
            if let center = viewModel.currentCoordinate {
                MapCircle(center: center, radius: CLLocationDistance(viewModel.radiusMeters))
                    .foregroundStyle(.blue.opacity(0.08))
                    .stroke(.blue.opacity(0.5), lineWidth: 1.5)
            }
            ForEach(mappableArticles) { article in
                if let coordinate = article.coordinate {
                    Marker(article.title, coordinate: coordinate.clCoordinate)
                        .tag(article)
                }
            }
        }
        .mapStyle(.standard)
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            cameraCenter = context.region.center
        }
        // Badge and "Search this area" share one top overlay so they stack
        // vertically — the centered button can't widen into the leading badge
        // at large Dynamic Type sizes.
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                HStack {
                    Text("^[\(mappableArticles.count) result](inflect: true)")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                        .accessibilityIdentifier("resultCountBadge")
                    Spacer(minLength: 0)
                }

                if showSearchArea {
                    Button {
                        if let center = cameraCenter {
                            Task { await viewModel.searchArea(center: center) }
                        }
                    } label: {
                        Label("Search this area", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
                    }
                    .accessibilityIdentifier("searchThisAreaButton")
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
        }
        .overlay(alignment: .bottomTrailing) {
            Button {
                withAnimation { position = .automatic }
            } label: {
                Image(systemName: "scope")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.blue)
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
            }
            .padding(16)
            .accessibilityLabel("Fit all results")
            .accessibilityIdentifier("recenterButton")
        }
        .animation(.easeInOut(duration: 0.2), value: showSearchArea)
        // Driving the sheet off the selection (not a separate bool) means
        // dismissing clears selectedArticle, so re-tapping the same pin reopens it.
        .sheet(item: $viewModel.selectedArticle) { article in
            ArticlePreviewSheet(article: article, selectedArticle: $viewModel.selectedArticle)
                .presentationDetents([.height(200), .medium])
                .presentationDragIndicator(.visible)
        }
    }
}

/// Bottom sheet preview for selected article on map
struct ArticlePreviewSheet: View {
    let article: Article
    @Binding var selectedArticle: Article?
    @State private var showingDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                // Content
                VStack(alignment: .leading, spacing: 8) {
                    Text(article.title)
                        .font(.headline)
                        .fontWeight(.semibold)
                        .lineLimit(2)
                        .foregroundStyle(.primary)

                    if let distance = article.distanceMeters {
                        HStack(spacing: 4) {
                            Image(systemName: "location.fill")
                                .font(.system(size: 10))
                            Text(DistanceFormatter.format(meters: distance))
                                .font(.subheadline)
                        }
                        .foregroundStyle(.blue)
                    }
                }

                Spacer()

                // Thumbnail
                if let thumbnailURL = article.thumbnailURL {
                    AsyncImageView(url: thumbnailURL, width: 80, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
                } else {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(
                            LinearGradient(
                                colors: [Color.blue.opacity(0.3), Color.purple.opacity(0.3)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 80, height: 80)
                        .overlay(
                            Image(systemName: "text.document")
                                .font(.system(size: 24))
                                .foregroundStyle(.white)
                        )
                }
            }

            if let extract = article.extract {
                Text(extract)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }

            Button {
                showingDetail = true
            } label: {
                HStack {
                    Text("View Details")
                        .fontWeight(.semibold)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    LinearGradient(
                        colors: [.blue, .blue.opacity(0.8)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .shadow(color: .blue.opacity(0.3), radius: 5, y: 2)
            }
        }
        .padding(20)
        .background(Color(.systemBackground))
        .sheet(isPresented: $showingDetail) {
            NavigationStack {
                ArticleDetailView(article: article)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") {
                                showingDetail = false
                            }
                        }
                    }
            }
        }
    }
}

#Preview {
    let viewModel = NearbyViewModel()
    viewModel.currentCoordinate = CLLocationCoordinate2D(latitude: 40.7484, longitude: -73.9857)
    viewModel.articles = [
        Article(
            id: "1",
            title: "Empire State Building",
            distanceMeters: 500,
            extract: "The Empire State Building is a 102-story Art Deco skyscraper in Midtown Manhattan.",
            coordinate: Article.Coordinate(latitude: 40.7484, longitude: -73.9857),
            category: "landmark"
        )
    ]
    return ArticleMapView(viewModel: viewModel)
        .environment(LocationManager())
}
