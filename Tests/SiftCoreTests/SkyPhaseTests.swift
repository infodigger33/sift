import Foundation
import Testing
@testable import SiftCore

@Suite struct SkyPhaseTests {
    private func phase(_ zone: String, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> SkyPhase {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        let date = calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        return SkyPhase.at(date, in: calendar.timeZone)
    }

    @Test func winterEveningsAreDarkEarly() {
        #expect(phase("America/New_York", 12, 25, 7, 30) == .sunrise)
        #expect(phase("America/New_York", 12, 25, 12) == .day)
        #expect(phase("America/New_York", 12, 25, 16, 30) == .sunset)
        #expect(phase("America/New_York", 12, 25, 18) == .night)
    }

    @Test func summerEveningsStayLight() {
        #expect(phase("America/New_York", 6, 21, 6) == .sunrise)
        #expect(phase("America/New_York", 6, 21, 18) == .day)
        #expect(phase("America/New_York", 6, 21, 20) == .sunset)
        #expect(phase("America/New_York", 6, 21, 23) == .night)
    }

    @Test func seasonsAreFlippedInTheSouth() {
        #expect(phase("Australia/Sydney", 12, 25, 18) == .day)
        #expect(phase("Australia/Sydney", 6, 21, 18) == .night)
    }

    @Test func everyZoneSeesAllFourPhasesEveryDay() {
        for zone in ["America/New_York", "Europe/London", "Asia/Tokyo", "Asia/Kolkata", "Australia/Sydney", "Pacific/Kiritimati", "UTC"] {
            for month in 1...12 {
                let seen = Set((0..<96).map { phase(zone, month, 15, $0 / 4, $0 % 4 * 15) })
                #expect(seen.count == 4, "\(zone), month \(month)")
                #expect(phase(zone, month, 15, 0) == .night)
                #expect(phase(zone, month, 15, 12) == .day)
            }
        }
    }
}
