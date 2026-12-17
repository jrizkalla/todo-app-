import SwiftData
import SwiftUI

/// The Brain Dump overlay: talk through what is on your mind and watch it become
/// to-dos.
///
/// Floats over whatever screen opened it, in glass, rather than pushing a
/// screen of its own: the list underneath stays visible, which keeps it clear
/// that nothing has been added to it yet. Everything here is staged — rows
/// appear, change and can be removed while the user talks — and nothing
/// reaches the store until Add.
///
/// The words on screen update with every syllable the recognizer guesses;
/// the rows update as fast as the on-device model can re-read the brain dump.
/// See `BrainDumpSession` for how the two are paced.
/// How the Brain Dump overlay opens.
struct BrainDumpLaunch: Equatable {
    /// With the keyboard up and the microphone off — the create button's tap,
    /// and the widget's. The mic on the button's wheel, and the Brain Dump
    /// control, listen instead.
    var typing: Bool
    /// The list the overlay was opened over. A to-do that names no list or
    /// date of its own is placed the way a new to-do in that list would be.
    var placement: ListDestination? = nil
}

struct BrainDumpView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let launch: BrainDumpLaunch
    let onClose: () -> Void

    @State private var session: BrainDumpSession?
    @State private var isShown = false
    @State private var isTyping = false
    @State private var typed = ""
    @State private var confirmingDiscard = false
    /// The staged rows' natural height, the height the list is actually
    /// given, and the height of the whole overlay — from which the room left
    /// for the list is worked out. See `listLimit(in:)`.
    @State private var listHeight: CGFloat = 0
    @State private var listFrameHeight: CGFloat = 0
    @State private var stackHeight: CGFloat = 0
    @State private var addedCount = 0
    @FocusState private var typingFocused: Bool
    @Namespace private var glass

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                scrim

                if let session, isShown {
                    VStack(spacing: 14) {
                        panel(session, maxListHeight: listLimit(in: proxy.size.height))
                        controls(session)
                    }
                    .padding(.horizontal, 12)
                    // Clear of the tab bar, with the mic where the create
                    // button was — but not with the keyboard up, which
                    // covers the tab bar anyway.
                    .padding(.bottom, typingFocused ? 8 : 8 + Theme.Metrics.createButtonTabBarClearance)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stackHeight = $0 }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .offset(y: 60).combined(with: .scale(scale: 0.94, anchor: .bottom)).combined(with: .opacity)
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .task {
            let session = BrainDumpSession(
                context: context,
                calendar: settings.calendar,
                placement: launch.placement
            )
            self.session = session
            // Typing starts with the field up, which focuses itself, and
            // leaves the microphone off until the mic is tapped.
            isTyping = launch.typing
            withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { isShown = true }
            await session.begin(listening: !launch.typing)
        }
        .onDisappear { session?.end() }
        .confirmationDialog(
            discardTitle,
            isPresented: $confirmingDiscard,
            titleVisibility: .visible
        ) {
            Button("Discard", role: .destructive, action: close)
            Button("Keep Going", role: .cancel) {}
        }
        .sensoryFeedback(.impact(weight: .light), trigger: session?.stage.items.count ?? 0) { old, new in new > old }
        .sensoryFeedback(.success, trigger: addedCount)
        .accessibilityAddTraits(.isModal)
    }

    /// The most the staged list may take: whatever the screen has left once
    /// everything else in the overlay is placed. The keyboard takes half the
    /// screen when typing, and without this the controls slid under it.
    private func listLimit(in available: CGFloat) -> CGFloat {
        let everythingElse = max(stackHeight - listFrameHeight, 0)
        return max(available - everythingElse - 16, 88)
    }

    // MARK: Backdrop

    /// Dims the app so the glass reads against it, without hiding it. Taps
    /// on it do nothing: a stray tap should not throw away a brain dump.
    private var scrim: some View {
        Rectangle()
            .fill(.black.opacity(isShown ? 0.28 : 0))
            .ignoresSafeArea()
            .contentShape(.rect)
            .onTapGesture { typingFocused = false }
            .accessibilityHidden(true)
            .animation(.easeOut(duration: 0.25), value: isShown)
    }

    // MARK: The panel

    private func panel(_ session: BrainDumpSession, maxListHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(session)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 10)

            if session.stage.isEmpty {
                emptyState(session)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            } else {
                stagedList(session, maxHeight: maxListHeight)
            }

            if let notice = notice(for: session) {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }

            if session.hasSpoken {
                transcript(session)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 34))
        .animation(Theme.Animation.listChange, value: session.stage.items)
        .animation(Theme.Animation.listChange, value: session.hasSpoken)
    }

    private func header(_ session: BrainDumpSession) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "waveform")
                .font(.headline)
                .foregroundStyle(.purple)
                .symbolEffect(.variableColor.iterative, isActive: session.transcriber.isListening && !reduceMotion)
            Text("Brain Dump")
                .font(.headline)
            status(session)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
            Spacer(minLength: 0)
            Button {
                if session.stage.isEmpty { close() } else { confirmingDiscard = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(.fill.tertiary, in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
    }

    @ViewBuilder
    private func status(_ session: BrainDumpSession) -> some View {
        if session.isFinishing {
            Text("Finishing…")
        } else if session.isReading {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Thinking")
            }
        } else {
            switch session.transcriber.phase {
            case .preparing: Text("Getting ready…")
            case .downloading(let done): Text("Downloading speech model \(done.formatted(.percent.precision(.fractionLength(0))))")
            case .listening: Text("Listening")
            case .finishing: Text("Finishing…")
            case .idle: Text(session.hasSpoken ? "Paused" : "")
            // Nothing to pause or resume: the notice says why, and typing is
            // the way in.
            case .unavailable: Text("")
            }
        }
    }

    private func emptyState(_ session: BrainDumpSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(session.hasSpoken ? "Looking for to-dos…" : isTyping ? "What's on your mind?" : "Talk through what's on your mind.")
                .font(.title3.weight(.semibold))
            if !session.hasSpoken {
                Text("Try “Call the dentist tomorrow, pick up milk, and the budget report for Work is due Friday.” \(isTyping ? "Write" : "Say") when, by when, which list, or that it repeats.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func notice(for session: BrainDumpSession) -> String? {
        if case .unavailable(let message) = session.readiness { return message }
        if case .unavailable(let message) = session.transcriber.phase { return message }
        return session.readingProblem
    }

    // MARK: Staged rows

    private func stagedList(_ session: BrainDumpSession, maxHeight: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(session.stage.items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Divider().padding(.leading, 52)
                    }
                    StagedTodoRow(item: item) {
                        withAnimation(Theme.Animation.listChange) { session.remove(item.id) }
                    }
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .offset(y: 8)),
                            removal: .opacity.combined(with: .scale(scale: 0.9, anchor: .leading))
                        )
                    )
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(listHeight, maxHeight))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listFrameHeight = $0 }
        .onDisappear { listFrameHeight = 0 }
        .defaultScrollAnchor(.bottom)
    }

    // MARK: Transcript

    private func transcript(_ session: BrainDumpSession) -> some View {
        ScrollView {
            Text(transcriptText(session))
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .animation(nil, value: session.volatileText)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: 92)
        .fixedSize(horizontal: false, vertical: true)
        .background(.fill.quaternary, in: .rect(cornerRadius: 22))
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .accessibilityLabel("What you said")
        .accessibilityValue(session.transcript)
    }

    /// The settled words in full colour and the recognizer's running guess
    /// dimmed, so the user can see which words may still change.
    private func transcriptText(_ session: BrainDumpSession) -> AttributedString {
        var settled = AttributedString(session.settledText)
        settled.foregroundColor = .primary
        guard !session.volatileText.isEmpty else { return settled }
        var guess = AttributedString((session.settledText.isEmpty ? "" : " ") + session.volatileText)
        guess.foregroundColor = .secondary
        return settled + guess
    }

    // MARK: Controls

    private func controls(_ session: BrainDumpSession) -> some View {
        VStack(spacing: 12) {
            if isTyping {
                typingField(session)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            GlassEffectContainer(spacing: 24) {
                HStack(spacing: 0) {
                    keyboardButton(session)
                        .frame(maxWidth: .infinity)
                    MicButton(transcriber: session.transcriber) {
                        if !session.transcriber.isListening { isTyping = false }
                        Task { await session.toggleListening() }
                    }
                    .frame(maxWidth: .infinity)
                    addButton(session)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: 560)
        }
        .animation(Theme.Animation.panel, value: isTyping)
    }

    private func keyboardButton(_ session: BrainDumpSession) -> some View {
        Button {
            isTyping.toggle()
            if isTyping {
                if session.transcriber.isListening { Task { await session.toggleListening() } }
                typingFocused = true
            } else {
                typingFocused = false
            }
        } label: {
            Image(systemName: isTyping ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: 19, weight: .medium))
                .frame(width: 54, height: 54)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("keyboard", in: glass)
        .accessibilityLabel(isTyping ? "Stop typing" : "Type instead")
    }

    private func addButton(_ session: BrainDumpSession) -> some View {
        let count = session.stage.items.count
        return Button {
            Task { await add(session) }
        } label: {
            Group {
                if session.isFinishing {
                    ProgressView()
                        .tint(.white)
                } else {
                    Label(count > 0 ? "Add \(count)" : "Add", systemImage: "checkmark")
                        .contentTransition(.numericText(value: Double(count)))
                }
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(count > 0 ? .white : .secondary)
            .frame(minWidth: 96, minHeight: 54)
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
        .glassEffect(
            count > 0 ? .regular.tint(.accentColor).interactive() : .regular,
            in: .capsule
        )
        .glassEffectID("add", in: glass)
        .disabled(count == 0 || session.isFinishing)
        .animation(Theme.Animation.quick, value: count)
        .accessibilityLabel(count == 1 ? "Add 1 to-do" : "Add \(count) to-dos")
    }

    private func typingField(_ session: BrainDumpSession) -> some View {
        HStack(spacing: 8) {
            TextField("Type a to-do, or several", text: $typed, axis: .vertical)
                .lineLimit(1...4)
                .focused($typingFocused)
                // Whenever the field comes up, from the keyboard button or
                // because the overlay opened for typing.
                .onAppear { typingFocused = true }
                .submitLabel(.send)
                .onSubmit { submitTyped(session) }
            Button {
                submitTyped(session)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(typed.isEmpty ? Color.secondary : Color.accentColor)
            .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel("Send")
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: 560)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }

    private func submitTyped(_ session: BrainDumpSession) {
        session.append(typed: typed)
        typed = ""
        typingFocused = true
    }

    // MARK: Finishing

    private var discardTitle: String {
        let count = session?.stage.items.count ?? 0
        return count == 1 ? "Discard 1 staged to-do?" : "Discard \(count) staged to-dos?"
    }

    private func add(_ session: BrainDumpSession) async {
        typingFocused = false
        if !typed.trimmingCharacters(in: .whitespaces).isEmpty {
            session.append(typed: typed)
            typed = ""
        }
        await session.finish()
        guard !session.stage.isEmpty else { return }
        session.commit(in: context)
        addedCount += 1
        close()
    }

    private func close() {
        session?.end()
        typingFocused = false
        withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) { isShown = false }
        Task {
            try? await Task.sleep(for: .milliseconds(220))
            onClose()
        }
    }
}

// MARK: - The mic

/// The big button: listening when tinted, with a halo that swells with the
/// voice so it is obvious the words are being heard.
private struct MicButton: View {
    let transcriber: BrainDumpTranscriber
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isListening: Bool { transcriber.isListening }
    private var isBusy: Bool {
        switch transcriber.phase {
        case .preparing, .downloading, .finishing: true
        default: false
        }
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if isBusy {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: isListening ? "pause.fill" : "mic.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 76, height: 76)
        }
        .buttonStyle(.plain)
        .glassEffect(
            .regular.tint(isListening ? .red : .purple).interactive(),
            in: .circle
        )
        .background {
            // The halo sits behind the glass, so the glass bends it.
            Circle()
                .fill((isListening ? Color.red : Color.purple).opacity(0.35))
                .scaleEffect(isListening && !reduceMotion ? 1 + transcriber.level * 0.55 : 1)
                .blur(radius: 10)
                .animation(.interactiveSpring(response: 0.18, dampingFraction: 0.7), value: transcriber.level)
        }
        .disabled(isBusy)
        .animation(Theme.Animation.quick, value: isListening)
        .accessibilityLabel(isListening ? "Pause listening" : "Start listening")
    }
}

// MARK: - A staged row

private struct StagedTodoRow: View {
    let item: StagedTodo
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Circle()
                .strokeBorder(.secondary.opacity(0.6), lineWidth: 1.5)
                .frame(width: 20, height: 20)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                .padding(.leading, 4)

            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.body)
                    .foregroundStyle(item.isDraft ? .secondary : .primary)
                    .contentTransition(.interpolate)
                if !item.notes.isEmpty {
                    Text(item.notes)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                let chips = Self.chips(for: item)
                if !chips.isEmpty {
                    ChipFlow(spacing: 6) {
                        ForEach(chips) { chip in
                            Label(chip.text, systemImage: chip.symbol)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .foregroundStyle(chip.tint)
                                .background(chip.tint.opacity(0.14), in: .capsule)
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .contentShape(.rect)
        .contextMenu {
            Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAction(named: "Remove", onRemove)
        .animation(Theme.Animation.quick, value: item)
    }

    private var accessibilityText: String {
        ([item.title] + Self.chips(for: item).map(\.text)).joined(separator: ", ")
    }

    struct Chip: Identifiable {
        let id: String
        let text: String
        let symbol: String
        let tint: Color
    }

    static func chips(for item: StagedTodo) -> [Chip] {
        var chips: [Chip] = []
        switch item.schedule {
        case .none:
            break
        case .day(let date, let hasTime):
            let isToday = Calendar.current.isDateInToday(date)
            chips.append(Chip(
                id: "when",
                text: ParsedSuggestion.describe(date, hasTime: hasTime).capitalizedFirst,
                symbol: isToday ? "star.fill" : "calendar",
                tint: isToday ? .yellow : .red
            ))
        case .week(let week):
            chips.append(Chip(id: "when", text: week.label, symbol: week.symbolName, tint: .green))
        case .anytime:
            chips.append(Chip(id: "when", text: "Anytime", symbol: "square.stack.3d.up", tint: .teal))
        }
        if let deadline = item.deadline {
            chips.append(Chip(
                id: "deadline",
                text: "Due " + ParsedSuggestion.describe(deadline.date, hasTime: deadline.hasTime),
                symbol: "flag.fill",
                tint: .orange
            ))
        }
        if let home = item.home {
            let symbol = switch home {
            case .project: "list.bullet"
            case .space: "square.stack"
            }
            chips.append(Chip(id: "home", text: home.name, symbol: symbol, tint: .blue))
        }
        if let duration = item.duration {
            chips.append(Chip(
                id: "duration",
                text: ParsedSuggestion.describe(duration: duration),
                symbol: "clock",
                tint: .indigo
            ))
        }
        if let alert = item.alert {
            chips.append(Chip(
                id: "alert",
                text: ParsedSuggestion.describe(alert, hasTime: true).capitalizedFirst,
                symbol: "bell.fill",
                tint: .pink
            ))
        }
        if let rule = item.recurrence {
            chips.append(Chip(id: "repeat", text: rule.summary.capitalizedFirst, symbol: "repeat", tint: .purple))
        }
        return chips
    }
}

private extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}

/// Chips laid out in lines, wrapping when a line is full.
private struct ChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
