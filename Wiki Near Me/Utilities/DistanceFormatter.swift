//
//  DistanceFormatter.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import Foundation

/// Formats distances using the viewer's locale (metric vs. imperial).
struct DistanceFormatter {
    // naturalScale picks the locale's preferred unit and scales it (ft/mi in the
    // US, m/km elsewhere), so we don't hardcode imperial.
    private static let formatter: MeasurementFormatter = {
        let formatter = MeasurementFormatter()
        formatter.unitOptions = .naturalScale
        formatter.numberFormatter.maximumFractionDigits = 1
        return formatter
    }()

    /// Format a distance in meters for display in the current locale.
    static func format(meters: Double?) -> String {
        guard let meters else { return "" }
        return formatter.string(from: Measurement(value: meters, unit: UnitLength.meters))
    }
}
