import Foundation

// LOCAL PATCH 202 (not upstream): the days of an "N days" window, worked out on day keys ("yyyy-MM-dd").
//
// Three Kern readouts counted one day too many or one day twice:
// - "Week" on a metric's page and the Heart page's "30 days" kept every day from `now − N × 24 h` on, which is
//   N + 1 days (the Trends page had been fixed for this in patch 193, these had not);
// - the 7-day averages under Today's and the Heart page's resting pulse and HRV appended the shown figure as
//   the newest day even when it belonged to yesterday (carried from the last night, or read before 04:00), so
//   yesterday was counted twice;
// - the steps average took today's count so far as one of its seven days, so it sank every morning.
// The arithmetic is on keys in UTC, so a daylight-saving change inside the window cannot add or drop a day.
// Presentation only: nothing stored changes (Analysis migration required: no).
public enum KernDayWindow {

    /// The first day of a window of `count` days that ends on `end` (inclusive), so the window holds exactly
    /// `count` days.
    public static func firstKey(endingOn end: String, count: Int) -> String {
        HealthspanWindow.dayKey(end, plus: -(max(1, count) - 1))
    }

    /// The `count` day keys ending on `end`, oldest first.
    public static func keys(endingOn end: String, count: Int) -> [String] {
        (0..<max(1, count)).reversed().map { HealthspanWindow.dayKey(end, plus: -$0) }
    }

    /// One value per day of the window, oldest first; a day without a value is left out. `shown` is the figure
    /// a page prints for the day it shows and stands in for the stored value of `shownDay`, the day it was
    /// measured on (the window's last day when nil). A figure carried from an earlier day therefore replaces that
    /// day's own value instead of being counted a second time as the last day.
    public static func values(byDay: [String: Double], endingOn end: String, count: Int,
                              shown: Double? = nil, shownDay: String? = nil) -> [Double] {
        var byDay = byDay
        if let shown, shown.isFinite { byDay[shownDay ?? end] = shown }
        return keys(endingOn: end, count: count).compactMap { byDay[$0] }
    }
}
