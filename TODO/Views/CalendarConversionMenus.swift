import SwiftUI
import EventKit
import SwiftData

/// "Convert to Event", with the calendars to choose from.
///
/// Reads the store's cached list rather than asking EventKit: a list builds
/// this menu for every row it draws.
struct ConvertToEventMenu: View {
    let todo: Todo
    let store: TodoStore
    let settings: AppSettings

    @State private var calendars = CalendarEventStore.shared

    var body: some View {
        if CalendarConverter.canConvert(todo) {
            Menu {
                if calendars.hasAccess {
                    ForEach(calendars.writableCalendars) { choice in
                        Button {
                            CalendarConverter(store: store).convertToEvent(
                                todo,
                                in: choice.id,
                                defaultDuration: settings.defaultEventDuration,
                                calendar: settings.calendar
                            )
                        } label: {
                            Label {
                                Text(choice.title)
                            } icon: {
                                Self.dot(Color(hex: choice.colorHex))
                            }
                        }
                    }
                    if calendars.writableCalendars.isEmpty {
                        Text("No calendars to add to")
                    }
                } else if EKEventStore.authorizationStatus(for: .event) == .denied {
                    // The system only asks once.
                    Text("Allow calendar access in Settings")
                } else {
                    Button("Allow Calendar Access…") {
                        Task { await calendars.requestAccess() }
                    }
                }
            } label: {
                Label("Convert to Event", systemImage: "calendar.badge.plus")
            }
        }
    }

    /// The calendar's color, as an image that keeps it: menus draw symbols in
    /// their own color whatever style they are given.
    private static func dot(_ color: Color) -> Image {
        #if os(macOS)
        let symbol = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [NSColor(color)]))
        return symbol.map(Image.init(nsImage:)) ?? Image(systemName: "circle.fill")
        #else
        let symbol = UIImage(systemName: "circle.fill")?
            .withTintColor(UIColor(color), renderingMode: .alwaysOriginal)
        return symbol.map(Image.init(uiImage:)) ?? Image(systemName: "circle.fill")
        #endif
    }
}

extension View {
    /// The menu behind a long press on a calendar event, wherever one is drawn.
    func calendarEventMenu(for event: CalendarEvent) -> some View {
        modifier(CalendarEventMenu(event: event))
    }

    /// Say so when a conversion could not write to the calendar.
    ///
    /// Attached once, at the app shell, like the undo toast: undo can fail
    /// from any screen.
    func calendarWriteErrorAlert() -> some View {
        modifier(CalendarWriteErrorAlert())
    }
}

private struct CalendarEventMenu: ViewModifier {
    let event: CalendarEvent
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings

    func body(content: Content) -> some View {
        content.contextMenu {
            Button {
                CalendarConverter(store: TodoStore(context: context))
                    .convertToTodo(event, calendar: settings.calendar)
            } label: {
                Label("Convert to To-Do", systemImage: "checkmark.circle")
                if let reason = event.convertibility.reason {
                    Text(reason)
                }
            }
            .disabled(event.convertibility != .allowed)
        }
    }
}

private struct CalendarWriteErrorAlert: ViewModifier {
    @State private var calendars = CalendarEventStore.shared

    func body(content: Content) -> some View {
        content.alert(
            "Couldn't Update Calendar",
            isPresented: Binding(
                get: { calendars.writeError != nil },
                set: { if !$0 { calendars.writeError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(calendars.writeError ?? "")
        }
    }
}
