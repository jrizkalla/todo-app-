import Foundation
import Testing
@testable import TODO

/// What is pushed on top of a tab, and what Back uncovers.
@MainActor
struct ListNavigatorTests {
    private let navigator = ListNavigator()
    private let project = ListDestination.project(UUID())
    private let space = ListDestination.space(UUID())

    private var screens: [ListRoute.Screen] { navigator.path.map(\.screen) }

    @Test func eachListOpensOnTopOfTheLast() {
        navigator.open(space)
        navigator.open(project)
        #expect(screens == [.list(space), .list(project)])

        // Back, as the stack does it.
        navigator.path.removeLast()
        #expect(navigator.topList?.screen == .list(space))
    }

    @Test func tappingTwiceOpensOnce() {
        navigator.open(project)
        navigator.open(project)
        #expect(screens == [.list(project)])
    }

    @Test func returningToAListByHeadingIsASeparateVisit() {
        navigator.open(space)
        navigator.open(project)
        navigator.open(space)
        #expect(screens == [.list(space), .list(project), .list(space)])
        #expect(Set(navigator.path).count == 3)
    }

    @Test func aListOpensOverTheCalendarItWasTappedOn() {
        navigator.open(space)
        navigator.openCalendar(for: space)
        navigator.open(project)
        #expect(screens == [.list(space), .calendar(space), .list(project)])
    }

    @Test func aTodoOpensOverItsListAndClosesBackToIt() throws {
        navigator.open(space)
        navigator.open(project)
        let route = try #require(navigator.topList)
        let todo = Todo(title: "Buy paint")

        navigator.setOpenTodo(todo, over: route)
        #expect(screens == [.list(space), .list(project), .todo(todo)])
        #expect(navigator.openTodo(over: route) == todo)
        // The list is still the one being worked in.
        #expect(navigator.topList == route)

        navigator.setOpenTodo(nil, over: route)
        #expect(screens == [.list(space), .list(project)])
        #expect(navigator.openTodo(over: route) == nil)
    }

    @Test func closingATodoNeverClosesAList() throws {
        navigator.open(space)
        let route = try #require(navigator.topList)
        navigator.open(project)
        navigator.setOpenTodo(nil, over: route)
        #expect(screens == [.list(space), .list(project)])
    }

    @Test func aListAlreadyLeftCannotOpenATodo() throws {
        navigator.open(project)
        let route = try #require(navigator.topList)
        navigator.popToRoot()
        navigator.setOpenTodo(Todo(title: "Late"), over: route)
        #expect(navigator.path.isEmpty)
    }
}
