//
//  DistanceFormatter.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import Foundation

/// Formats distances for the viewer's locale.
///
/// Metric locales get m/km. Everyone else gets feet and miles only: we pick the
/// unit ourselves rather than using `.naturalScale`, which shows yards for
/// mid-range distances in US/UK locales (#22).
struct DistanceFormatter {
    /// Below this distance we show feet; at or above it, miles. 0.1 mi = 528 ft.
    static let feetToMilesThresholdMeters = 0.1 * 1609.344

    /// Format a distance in meters for display in the given locale.
    static func format(meters: Double?, locale: Locale = .current) -> String {
        guard let meters else { return "" }
        let distance = Measurement(value: meters, unit: UnitLength.meters)

        if locale.measurementSystem == .metric {
            return metricFormatter(locale: locale).string(from: distance)
        }

        if meters < feetToMilesThresholdMeters {
            let feet = distance.converted(to: .feet)
            let rounded = Measurement(value: feet.value.rounded(), unit: UnitLength.feet)
            return imperialFormatter(locale: locale, fractionDigits: 0).string(from: rounded)
        }
        return imperialFormatter(locale: locale, fractionDigits: 1)
            .string(from: distance.converted(to: .miles))
    }

    // MARK: - Formatters

    // Cached per locale identifier: these are called for every list row.
    private static var cache: [String: MeasurementFormatter] = [:]
    private static let cacheLock = NSLock()

    private static func cachedFormatter(
        key: String,
        make: () -> MeasurementFormatter
    ) -> MeasurementFormatter {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let existing = cache[key] { return existing }
        let formatter = make()
        cache[key] = formatter
        return formatter
    }

    private static func metricFormatter(locale: Locale) -> MeasurementFormatter {
        cachedFormatter(key: "metric|\(locale.identifier)") {
            let formatter = MeasurementFormatter()
            formatter.locale = locale
            formatter.unitOptions = .naturalScale
            formatter.numberFormatter.maximumFractionDigits = 1
            return formatter
        }
    }

    private static func imperialFormatter(locale: Locale, fractionDigits: Int) -> MeasurementFormatter {
        cachedFormatter(key: "imperial\(fractionDigits)|\(locale.identifier)") {
            let formatter = MeasurementFormatter()
            formatter.locale = locale
            // providedUnit: show exactly the unit we converted to (ft or mi),
            // never let the formatter rescale it to yards.
            formatter.unitOptions = .providedUnit
            formatter.numberFormatter.locale = locale
            formatter.numberFormatter.minimumFractionDigits = fractionDigits
            formatter.numberFormatter.maximumFractionDigits = fractionDigits
            return formatter
        }
    }
}
