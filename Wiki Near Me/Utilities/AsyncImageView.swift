//
//  AsyncImageView.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import SwiftUI

/// Reusable async image view with placeholder
struct AsyncImageView: View {
    let url: URL?
    let width: CGFloat?
    let height: CGFloat?
    
    init(url: URL?, width: CGFloat? = nil, height: CGFloat? = nil) {
        self.url = url
        self.width = width
        self.height = height
    }
    
    var body: some View {
        // A non-greedy Color.clear defines the layout box; the image is drawn in
        // an overlay (which never changes layout size) and clipped. This is what
        // keeps a wide/landscape thumbnail from overflowing: a `.aspectRatio(.fill)`
        // image placed directly in a `.frame(width: nil, height:)` reports its
        // natural fill width (240 × aspect — wider than the screen for landscape
        // images), which pushes the parent VStack past the viewport and breaks
        // its padding. Sizing the box independently of the image avoids that.
        frameBox
            .overlay { imageContent }
            .clipped()
    }

    /// The layout box. A fixed width pins an exact size (e.g. 80×80 thumbnails);
    /// a nil width fills the available width at the given height (the detail banner).
    @ViewBuilder
    private var frameBox: some View {
        if let width {
            Color.clear.frame(width: width, height: height)
        } else {
            Color.clear.frame(maxWidth: .infinity).frame(height: height)
        }
    }

    @ViewBuilder
    private var imageContent: some View {
        if let url = url {
            AsyncImage(url: url) { phase in
                switch phase {
                case .empty:
                    ProgressView()
                case .success(let image):
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                case .failure:
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                @unknown default:
                    EmptyView()
                }
            }
        } else {
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
        }
    }
}
