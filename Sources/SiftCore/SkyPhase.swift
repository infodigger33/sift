import Foundation

/// The part of the day the home screen's scene shows.
///
/// Worked out from the clock, the date and the time zone alone, so Sift never has to ask where you are.
/// Sunrise and sunset move with the seasons and are usually within an hour of the real ones.
public enum SkyPhase: String, CaseIterable, Sendable {
    case sunrise, day, sunset, night

    public static func at(_ date: Date, in zone: TimeZone = .current) -> SkyPhase {
        let sun = sunTimes(on: date, in: zone)
        let seconds = date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))
        let hour = (seconds / 3600).truncatingRemainder(dividingBy: 24)
        switch hour {
        case (sun.rise - 0.5)..<(sun.rise + 1.5): return .sunrise
        case (sun.rise + 1.5)..<(sun.set - 1.25): return .day
        case (sun.set - 1.25)..<(sun.set + 0.5): return .sunset
        default: return .night
        }
    }

    /// Rough sunrise and sunset, in hours on the local clock.
    static func sunTimes(on date: Date, in zone: TimeZone) -> (rise: Double, set: Double) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let year = calendar.component(.year, from: date)
        func offset(month: Int) -> Int {
            zone.secondsFromGMT(for: calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? date)
        }
        let january = offset(month: 1), july = offset(month: 7)
        // Clocks go forward in summer, which tells the two halves of the world apart.
        // Places that never change their clocks are mostly nearer the equator.
        let latitude: Double = july > january ? 40 : july < january ? -35 : 25
        let day = Double(calendar.ordinality(of: .day, in: .year, for: date) ?? 1)
        let tilt = -23.44 * cos(2 * .pi * (day + 10) / 365) * .pi / 180
        let halfDay = acos(-tan(latitude * .pi / 180) * tan(tilt)) * 12 / .pi
        let noon = 12 + Double(zone.secondsFromGMT(for: date) - min(january, july)) / 3600
        return (noon - halfDay, noon + halfDay)
    }
}
