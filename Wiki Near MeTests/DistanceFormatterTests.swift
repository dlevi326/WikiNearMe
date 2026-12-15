//
//  DistanceFormatterTests.swift
//  Wiki Near MeTests
//

import Foundation
import Testing
@testable import Wiki_Near_Me

struct DistanceFormatterTests {
    private let us = Locale(identifier: "en_US")
    private let uk = Locale(identifier: "en_GB")
    private let metric = Locale(identifier: "fr_FR")

    @Test func nilDistanceIsEmpty() {
        #expect(DistanceFormatter.format(meters: nil, locale: us) == "")
    }

    @Test func shortDistancesUseFeet() {
        #expect(DistanceFormatter.format(meters: 30, locale: us) == "98 ft")
        #expect(DistanceFormatter.format(meters: 150, locale: us) == "492 ft")
    }

    @Test func longerDistancesUseMiles() {
        #expect(DistanceFormatter.format(meters: 161, locale: us) == "0.1 mi")
        #expect(DistanceFormatter.format(meters: 400, locale: us) == "0.2 mi")
        #expect(DistanceFormatter.format(meters: 3219, locale: us) == "2.0 mi")
    }

    @Test(arguments: [10.0, 50, 100, 160, 161, 200, 300, 500, 800, 1500, 5000, 8047])
    func neverShowsYards(meters: Double) {
        for locale in [us, uk] {
            let text = DistanceFormatter.format(meters: meters, locale: locale)
            #expect(!text.contains("yd"), "\(meters) m in \(locale.identifier) gave \(text)")
            #expect(text.hasSuffix("ft") || text.hasSuffix("mi"), "\(text)")
        }
    }

    @Test func metricLocalesKeepMetricUnits() {
        let text = DistanceFormatter.format(meters: 500, locale: metric)
        #expect(text.contains("m"))
        #expect(!text.contains("ft") && !text.contains("mi"))
    }
}
