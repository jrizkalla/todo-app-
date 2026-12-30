import Foundation
import Testing
@testable import TODO

/// Which scale a calendar opens on before the user has picked one.
@MainActor
struct CalendarScaleTests {
    @Test(arguments: [700.0, 744, 834, 1210, 1600])
    func wideCalendarsOpenOnTheWeek(width: Double) {
        #expect(CalendarView.Scale.standard(forWidth: width) == .week)
    }

    @Test(arguments: [320.0, 402, 440, 514, 699])
    func narrowCalendarsOpenOnTheDay(width: Double) {
        #expect(CalendarView.Scale.standard(forWidth: width) == .day)
    }
}
