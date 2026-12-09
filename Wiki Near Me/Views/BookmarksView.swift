//
//  BookmarksView.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import SwiftUI
import SwiftData

/// View showing bookmarked articles
struct BookmarksView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Bookmark.createdAt, order: .reverse) private var bookmarks: [Bookmark]
    @State private var selectedArticle: Article?
    @State private var showingDetail = false
    @State private var searchText = ""

    private var filteredBookmarks: [Bookmark] {
        guard !searchText.isEmpty else { return bookmarks }
        let query = searchText.lowercased()
        return bookmarks.filter {
            $0.title.lowercased().contains(query) || $0.extract.lowercased().contains(query)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [Color(.systemBackground), Color(.systemGroupedBackground)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                if bookmarks.isEmpty {
                    ContentUnavailableView(
                        "No Bookmarks",
                        systemImage: "bookmark",
                        description: Text("Bookmark articles from the Nearby tab to see them here")
                    )
                } else if filteredBookmarks.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List {
                        ForEach(filteredBookmarks) { bookmark in
                            Button {
                                selectedArticle = bookmark.toArticle()
                                showingDetail = true
                            } label: {
                                BookmarkRowView(bookmark: bookmark)
                            }
                            .buttonStyle(.plain)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    delete(bookmark)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .accessibilityIdentifier("bookmarkRow")
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Bookmarks")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, prompt: "Search bookmarks")
            .sheet(isPresented: $showingDetail) {
                if let article = selectedArticle {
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
    }

    private func delete(_ bookmark: Bookmark) {
        modelContext.delete(bookmark)
        try? modelContext.save()
    }
}

/// Individual bookmark row
struct BookmarkRowView: View {
    let bookmark: Bookmark

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            // Thumbnail
            if let thumbnailURLString = bookmark.thumbnailURLString,
               let url = URL(string: thumbnailURLString) {
                AsyncImageView(url: url, width: 80, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(
                        LinearGradient(
                            colors: [Color.orange.opacity(0.3), Color.pink.opacity(0.3)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 80, height: 80)
                    .overlay(
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(.white)
                    )
            }

            // Content
            VStack(alignment: .leading, spacing: 6) {
                Text(bookmark.title)
                    .font(.headline)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                    .foregroundStyle(.primary)

                Text(bookmark.extract)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text("Saved \(bookmark.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            // Chevron
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(bookmark.title)
        .accessibilityHint("Opens bookmarked article")
    }
}

#Preview {
    BookmarksView()
        .modelContainer(for: Bookmark.self, inMemory: true)
}
