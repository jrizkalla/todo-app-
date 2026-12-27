import Testing
@testable import TODO

/// The Today progress bar takes the color of the project or space with the
/// most finished work; ties are left for the view to settle at random.
struct ProgressTintTests {
    private let work = ColorSource(id: "work", hex: "#0A84FF")
    private let home = ColorSource(id: "home", hex: "#32D74B")
    private let errands = ColorSource(id: "errands", hex: "#FF453A")

    @Test func nothingFinishedLeavesTheAccent() {
        #expect(ProgressTint.leaders([]).isEmpty)
    }

    @Test func theSourceWithTheMostFinishedWorkLeads() {
        #expect(ProgressTint.leaders([work, home, home, errands]) == [home])
    }

    @Test func aTieReturnsEveryLeaderAndNoOneElse() {
        let leaders = ProgressTint.leaders([work, home, errands, home, work])
        #expect(Set(leaders) == [work, home])
    }

    @Test func aTieComesBackInTheSameOrderEveryTime() {
        let first = ProgressTint.leaders([work, home, errands])
        for _ in 0..<20 {
            #expect(ProgressTint.leaders([errands, home, work]) == first)
        }
    }

    @Test func twoSourcesSharingAColorCountSeparately() {
        // Two red projects with two each lose to one blue space with three.
        let red1 = ColorSource(id: "a", hex: "#FF453A")
        let red2 = ColorSource(id: "b", hex: "#FF453A")
        let leaders = ProgressTint.leaders([red1, red1, red2, red2, work, work, work])
        #expect(leaders == [work])
    }
}
