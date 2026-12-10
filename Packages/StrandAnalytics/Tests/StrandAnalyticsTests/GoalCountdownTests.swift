import XCTest
@testable import StrandAnalytics

// LOCAL PATCH 222: the one countdown every goal screen reads.
final class GoalCountdownTests: XCTestCase {

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }

    private func date(_ text: String) -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)!
    }

    /// The target day counts in full: the goal ends at the next midnight.
    func testEndIsTheEndOfTheTargetDay() {
        let end = GoalCountdown.end(targetDay: date("2026-12-31T09:30:00+01:00"), calendar: calendar)
        XCTAssertEqual(end, date("2027-01-01T00:00:00+01:00"))
    }

    /// One rounding for every screen: 26.3 weeks read as 26, never 27 on one page and 26 on the next.
    func testWeeksLeftRoundsToTheNearestWeek() {
        let end = date("2027-01-01T00:00:00+01:00")
        XCTAssertEqual(GoalCountdown.weeksLeft(end: end, now: end.addingTimeInterval(-26.3 * 7 * 86_400)), 26)
        XCTAssertEqual(GoalCountdown.weeksLeft(end: end, now: end.addingTimeInterval(-26.6 * 7 * 86_400)), 27)
        XCTAssertEqual(GoalCountdown.weeksLeft(end: end, now: end.addingTimeInterval(-2 * 86_400)), 1,
                       "a goal still running has at least a week")
        XCTAssertEqual(GoalCountdown.weeksLeft(end: end, now: end), 0)
        XCTAssertEqual(GoalCountdown.weeksLeft(end: end, now: end.addingTimeInterval(86_400)), 0)
    }

    /// The need is over the unrounded weeks, so a pace equal to it finishes exactly at the end.
    func testNeededPerWeekIsOverTheUnroundedWeeks() throws {
        let end = date("2027-01-01T00:00:00+01:00")
        let now = end.addingTimeInterval(-26.3 * 7 * 86_400)
        let needed = try XCTUnwrap(GoalCountdown.neededPerWeek(remaining: 1_643_276, end: end, now: now))
        XCTAssertEqual(needed, 1_643_276 / 26.3, accuracy: 1e-6)
        XCTAssertEqual(now.addingTimeInterval(1_643_276 / needed * 7 * 86_400).timeIntervalSince(end), 0, accuracy: 1e-3)
    }

    func testNeededPerWeekInTheLastWeekAndAfter() {
        let end = date("2027-01-01T00:00:00+01:00")
        XCTAssertEqual(GoalCountdown.neededPerWeek(remaining: 700, end: end, now: end.addingTimeInterval(-3 * 86_400)), 700,
                       "never spread over less than one week")
        XCTAssertNil(GoalCountdown.neededPerWeek(remaining: 0, end: end, now: end.addingTimeInterval(-86_400)))
        XCTAssertNil(GoalCountdown.neededPerWeek(remaining: 10, end: end, now: end))
    }
}
