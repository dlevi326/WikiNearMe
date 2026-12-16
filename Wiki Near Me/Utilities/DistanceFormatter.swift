//
//  DistanceFormatter.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import Foundation

/// Formats distances using the viewer's locale (metric vs. imperial).
struct DistanceFormatter {
    /// Below this, imperial distances show in feet; at or above it, in miles.
    static let feetThresholdMeters = Measurement(value: 0.1, unit: UnitLength.miles).converted(to: .meters).value

    /// Format a distance in meters for display in the given locale.
    static func format(meters: Double?, locale: Locale = .current) -> String {
        guard let meters else { return "" }

        let formatter = MeasurementFormatter()
        formatter.locale = locale
        let distance = Measurement(value: meters, unit: UnitLength.meters)

        // naturalScale (and even the .road usage style) picks yards for mid-range
        // distances in US/UK locales, so for imperial we choose ft or mi ourselves
        // and use providedUnit so the formatter doesn't rescale.
        guard locale.measurementSystem == .us || locale.measurementSystem == .uk else {
            formatter.unitOptions = .naturalScale
            formatter.numberFormatter.maximumFractionDigits = 1
            return formatter.string(from: distance)
        }

        formatter.unitOptions = .providedUnit
        if meters < feetThresholdMeters {
            formatter.numberFormatter.maximumFractionDigits = 0
            return formatter.string(from: distance.converted(to: .feet))
        }
        formatter.numberFormatter.minimumFractionDigits = 1
        formatter.numberFormatter.maximumFractionDigits = 1
        return formatter.string(from: distance.converted(to: .miles))
    }
}
