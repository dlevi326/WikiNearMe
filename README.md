# Wiki Near Me

A SwiftUI iOS app that discovers Wikipedia articles near your location (or any
place you search), using Wikipedia's MediaWiki and REST APIs.

## Features

- **Nearby discovery** — geosearch + near-coordinate search around your location.
- **Adjustable radius** — 0.1–5 mi slider; results refresh when you release it.
- **List & map views** — browse results as cards or pins.
- **Sorting** — Smart Sort (quality-weighted), Nearest First, or Most Popular
  (30-day Wikipedia pageviews, cached 24h).
- **Bookmarks** — saved locally with SwiftData.
- **Graceful fallback** — if location is denied, falls back to a demo location
  (Times Square, NYC) with an in-app banner to open Settings.

## Requirements

- Xcode 16+ (Swift 5.9+, SwiftData, `@Observable`)
- iOS 17+ deployment target

## Build & Run

Open `Wiki Near Me.xcodeproj` in Xcode and run (`Cmd+R`) on an iOS 17+
simulator or device.

To test location behavior in the simulator: **Features → Location → Custom
Location**.

Command line:

```sh
xcodebuild -project "Wiki Near Me.xcodeproj" -scheme "Wiki Near Me" \
  -destination 'platform=iOS Simulator,name=iPhone 17' build
```

## Architecture

State flows through SwiftUI's Environment rather than `ObservableObject`:

- `LocationManager` (`@Observable`, `@MainActor`) — permissions + one-shot
  location fix, bridging `CLLocationManagerDelegate` callbacks.
- `NearbyViewModel` (`@Observable`, `@MainActor`) — fetch orchestration,
  curation, sorting, and location autocomplete via `MKLocalSearchCompleter`.
- `WikipediaClient` (`actor`) — API calls with in-memory summary and pageview
  caches.

Typical flow: location → parallel geosearch + nearcoord fetch → merge/dedupe →
concurrent summary enrichment (windowed at 8) → distance fill → radius filter →
curation (≥280-char extract, no disambiguation) → sort → display. Pageviews are
fetched in the background and merged in.

Bookmarks are the only persisted data (SwiftData `Bookmark` model); search
results are ephemeral.

## Project Structure

```
Wiki Near Me/
  Models/       Article, Bookmark
  Services/     WikipediaClient (actor), LocationManager
  ViewModels/   NearbyViewModel
  Views/        Nearby, ArticleList, ArticleMap, ArticleDetail, Bookmarks
  Utilities/    AsyncImageView, DistanceFormatter, SafariView
docs/           Privacy policy (served via GitHub Pages)
```

## Privacy

Your coordinates are sent to Wikipedia's public APIs to find nearby articles.
The app itself does not collect, store, or track your location. See
[docs/privacy-policy.md](docs/privacy-policy.md).
