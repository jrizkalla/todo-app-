import Foundation
import Testing
@testable import TODO

/// The order of the Today cards, as dragged and as saved.
struct TodayCardOrderTests {
    @Test func nothingSavedIsTheDefaultOrder() {
        #expect(TodayCard.order(saved: []) == TodayCard.allCases)
    }

    @Test func aSavedOrderLoadsAsSaved() {
        let saved = ["weather", "anyTime", "schedule"]
        #expect(TodayCard.order(saved: saved) == [.weather, .anyTime, .schedule])
    }

    @Test func cardsMissingFromTheSavedOrderGoAtTheEnd() {
        #expect(TodayCard.order(saved: ["anyTime"]) == [.anyTime, .weather, .schedule])
    }

    @Test func unknownAndRepeatedNamesAreDropped() {
        let saved = ["anyTime", "stocks", "anyTime", "schedule"]
        #expect(TodayCard.order(saved: saved) == [.anyTime, .schedule, .weather])
    }

    @Test func draggingDownPutsTheCardUnderItsTarget() {
        let order: [TodayCard] = [.schedule, .anyTime, .weather]
        #expect(TodayCard.moving(.schedule, to: .anyTime, in: order) == [.anyTime, .schedule, .weather])
        #expect(TodayCard.moving(.schedule, to: .weather, in: order) == [.anyTime, .weather, .schedule])
    }

    @Test func draggingUpPutsTheCardOverItsTarget() {
        let order: [TodayCard] = [.schedule, .anyTime, .weather]
        #expect(TodayCard.moving(.weather, to: .schedule, in: order) == [.weather, .schedule, .anyTime])
    }

    @Test func droppingOnItselfChangesNothing() {
        let order: [TodayCard] = [.schedule, .anyTime, .weather]
        #expect(TodayCard.moving(.anyTime, to: .anyTime, in: order) == order)
    }

    @Test func theOrderSurvivesARelaunch() throws {
        let suite = "TodayCardOrderTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.todayCardOrder = [.anyTime, .weather, .schedule]

        #expect(AppSettings(defaults: defaults).todayCardOrder == [.anyTime, .weather, .schedule])
    }
}
