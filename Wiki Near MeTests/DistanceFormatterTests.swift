import Foundation
import Testing
@testable import Wiki_Near_Me

struct DistanceFormatterTests {
    private let us = Locale(identifier: "en_US")
    private let uk = Locale(identifier: "en_GB")
    private let metric = Locale(identifier: "de_DE")

    @Test func imperialUsesFeetBelowThreshold() {
        #expect(DistanceFormatter.format(meters: 10, locale: us) == "33 ft")
        #expect(DistanceFormatter.format(meters: 160, locale: us) == "525 ft")
    }

    @Test func imperialUsesMilesAtAndAboveThreshold() {
        #expect(DistanceFormatter.format(meters: DistanceFormatter.feetThresholdMeters, locale: us) == "0.1 mi")
        #expect(DistanceFormatter.format(meters: 320, locale: us) == "0.2 mi")
        #expect(DistanceFormatter.format(meters: 5000, locale: us) == "3.1 mi")
    }

    @Test(arguments: [1.0, 100, 150, 160, 161, 200, 320, 500, 914, 1500, 10_000])
    func imperialNeverShowsYards(meters: Double) {
        for locale in [us, uk] {
            #expect(!DistanceFormatter.format(meters: meters, locale: locale).contains("yd"))
        }
    }

    @Test func metricKeepsMetersAndKilometers() {
        #expect(DistanceFormatter.format(meters: 320, locale: metric) == "320 m")
        #expect(DistanceFormatter.format(meters: 5000, locale: metric) == "5 km")
    }

    @Test func nilIsEmpty() {
        #expect(DistanceFormatter.format(meters: nil) == "")
    }
}
