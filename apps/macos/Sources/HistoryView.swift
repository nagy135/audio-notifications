import SwiftUI

// Match the phone's thread colors, with darker inks on light backgrounds.
private func ink(_ index: Int?, _ scheme: ColorScheme) -> Color {
    guard let index else { return .secondary }
    let palette = scheme == .dark
        ? [0xb7f36b, 0x86c5ff, 0xbeaff6, 0x83d5c6, 0xefbd83, 0xf7a9c5]
        : [0x39751c, 0x1e66ad, 0x7253b6, 0x127465, 0x965513, 0xaa3e72]
    let value = palette[index % palette.count]
    return Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255,
                 blue: Double(value & 255) / 255)
}

private struct Selection: Identifiable {
    let record: HistoryMessage
    let colorIndex: Int?
    var id: String { record.id }
}

struct HistoryView: View {
    @ObservedObject var listener: Listener
    @State private var query = ""
    @State private var folded = [Date: Set<HistoryDay.Group.Key>]()
    @State private var selected: Selection?
    @FocusState private var searching: Bool
    @Environment(\.calendar) private var calendar
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let days = HistoryDay.timeline(listener.messages, query: query, calendar: calendar)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search messages or threads", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onExitCommand { query = ""; searching = false }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(searching ? Color.accentColor : .clear))
            .padding(.horizontal, 20).padding(.bottom, 14)
            .background(Button("Find") { searching = true }.keyboardShortcut("f").hidden())
            Divider()
            if days.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: query.isEmpty ? "waveform" : "magnifyingglass")
                        .font(.system(size: 30)).foregroundStyle(.secondary)
                    Text(query.isEmpty ? "No messages yet" : "No matching messages")
                        .font(.headline)
                    Text(query.isEmpty ? "Messages received on this Mac will appear here." : "Try a different word or thread title.")
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(days) { day in
                            Section {
                                ForEach(day.groups) { group in
                                    ThreadRows(group: group, folded: $folded[day.id],
                                               filtering: !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                               activeID: listener.active?.id, replayID: listener.replayID,
                                               toggleReplay: listener.toggleReplay) { selected = $0 }
                                }
                            } header: {
                                TimelineView(.everyMinute) { context in
                                    let today = calendar.isDate(day.id, inSameDayAs: context.date)
                                    HStack {
                                        let date = Date.FormatStyle.dateTime.weekday().day().month()
                                        Text(day.id, format: calendar.isDate(day.id, equalTo: context.date, toGranularity: .year)
                                             ? date : date.year())
                                        Spacer()
                                        Text(day.age(on: context.date, calendar: calendar))
                                            .foregroundStyle(ink(today ? 0 : 4, scheme))
                                    }
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(.horizontal, 20).frame(height: 34)
                                    .background(Color(nsColor: .windowBackgroundColor))
                                }
                            }
                        }
                    }
                }
                .background(Color(nsColor: .textBackgroundColor))
                .id(query)
            }
        }
        .sheet(item: $selected, onDismiss: listener.stopReplay) { selection in
            MessageDetail(listener: listener, record: selection.record, colorIndex: selection.colorIndex)
        }
    }
}

private struct ThreadRows: View {
    let group: HistoryDay.Group
    @Binding var folded: Set<HistoryDay.Group.Key>?
    let filtering: Bool
    let activeID: String?
    let replayID: String?
    let toggleReplay: (HistoryMessage) -> Void
    let select: (Selection) -> Void
    @Environment(\.colorScheme) private var scheme

    private var color: Color { ink(group.colorIndex, scheme) }
    private var collapsed: Bool { !filtering && folded?.contains(group.id) == true }

    var body: some View {
        if let latest = group.messages.first, latest.threadId != nil {
            Button { folded = (folded ?? []).symmetricDifference([group.id]) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch").frame(width: 14)
                    Text(latest.threadTitle ?? "Message").fontWeight(.semibold).lineLimit(1)
                    Text("\(group.messages.count)").monospacedDigit().opacity(0.85)
                    Spacer()
                    if !filtering {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.caption.bold()).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(color)
                .padding(.horizontal, 20).padding(.top, 13).padding(.bottom, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(filtering)
            .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        }
        if !collapsed {
            ForEach(group.messages) { message in
                MessageRow(message: message, color: color, first: message.id == group.messages.first?.id,
                           last: message.id == group.messages.last?.id, activeID: activeID,
                           replaying: replayID == message.id, toggleReplay: { toggleReplay(message) }) {
                    select(Selection(record: message, colorIndex: group.colorIndex))
                }
            }
        }
        Divider().padding(.horizontal, 20)
    }
}

private struct MessageRow: View {
    let message: HistoryMessage
    let color: Color
    let first: Bool
    let last: Bool
    let activeID: String?
    let replaying: Bool
    let toggleReplay: () -> Void
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        let live = activeID == message.id
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(message.receivedAt, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 41, alignment: .trailing).lineLimit(1)
                    Text(message.displayText).font(.system(size: 14)).lineSpacing(2).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 42).padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Open full message and replay controls")

            if live {
                Image(systemName: "waveform")
                    .foregroundStyle(color)
                    .frame(width: 36, height: 32)
                    .accessibilityLabel("Playing notification")
            } else {
                Button(action: toggleReplay) {
                    Image(systemName: replaying ? "stop.fill" : "play.fill")
                        .foregroundStyle(replaying ? color : .secondary)
                        .frame(width: 36, height: 32)
                        .contentShape(Rectangle())
                }
                .disabled(activeID != nil)
                .accessibilityLabel(replaying ? "Stop replay" : "Replay message")
                .help(replaying ? "Stop replay" : "Replay message")
            }
        }
        .buttonStyle(.plain)
        .padding(.trailing, 10)
        .overlay(alignment: .leading) {
            GeometryReader { proxy in
                let center: CGFloat = 18
                Path { path in
                    path.move(to: CGPoint(x: 7, y: first ? center : 0))
                    path.addLine(to: CGPoint(x: 7, y: last ? center : proxy.size.height))
                }.stroke(color.opacity(0.5), lineWidth: 1.5)
                Circle().fill(color).frame(width: 7, height: 7).position(x: 7, y: center)
            }.frame(width: 14).padding(.leading, 20).allowsHitTesting(false)
        }
        .background(color.opacity(hovered || live || replaying ? 0.09 : 0))
        .onHover { hovered = $0 }
    }
}

struct MessageDetail: View {
    @ObservedObject var listener: Listener
    let record: HistoryMessage
    let colorIndex: Int?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let playing = listener.replayID == record.id
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if record.threadId != nil { Image(systemName: "arrow.triangle.branch") }
                Text(record.threadTitle ?? "Message")
                    .font(.system(size: 18, weight: .semibold, design: .rounded)).lineLimit(3)
            }
            .foregroundStyle(ink(colorIndex, scheme))
            Text(record.receivedAt.formatted(date: .complete, time: .standard)).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                Text(record.displayText).font(.system(size: 16)).lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            .frame(minHeight: 100, idealHeight: 240, maxHeight: 270)
            if let id = record.threadId {
                Text("Thread ID  \(id)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if !listener.replayError.isEmpty {
                Text(listener.replayError).foregroundStyle(.red)
            }
            Divider()
            HStack {
                Button { listener.toggleReplay(record) } label: {
                    Label(playing ? "Stop replay" : "Replay", systemImage: playing ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(ink(colorIndex, .light))
                .disabled(listener.active != nil)
                if !listener.activity.isEmpty { Text(listener.activity).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.controlSize(.large)
        }
        .padding(24).frame(width: 470)
        .onDisappear { listener.stopReplay() }
    }
}
