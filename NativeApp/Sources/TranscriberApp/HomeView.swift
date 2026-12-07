import SwiftUI
import TranscriberCore

struct HomeView: View {
    let model: AppModel
    @State private var query = ""
    @FocusState private var searching: Bool

    private var people: [Person] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return model.snapshot.people }
        return model.snapshot.people.filter { $0.name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(model: model)
            if let latest = model.snapshot.recent.first {
                LatestCard(model: model, transcript: latest, copyShortcut: !searching).padding(.horizontal, 12).padding(.bottom, 10)
                SearchField(text: $query).focused($searching).padding(.horizontal, 12).padding(.bottom, 6)
                HStack {
                    Text("People")
                    Spacer()
                    Text("\(model.snapshot.counts["complete", default: model.snapshot.recent.count]) saved")
                }.font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 4)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(people) { person in
                            Divider()
                            PersonRow(person: person) { model.openContact(key: person.key) }
                        }
                        if people.isEmpty {
                            Text("No one matches “\(query)”").font(.caption).foregroundStyle(.secondary).padding(16)
                        }
                    }
                }.frame(maxHeight: 290).fixedSize(horizontal: false, vertical: true)
            } else {
                EmptyInboxView(needsSetup: !model.canCapture, setup: { model.route = .setup })
            }
            NoticeLine(model: model)
            Divider()
            CallStatusLine(model: model)
        }
    }
}

struct HomeHeader: View {
    let model: AppModel

    private var dot: Color {
        switch model.phase {
        case .connected, .transcribing: .green
        case .reconnecting, .checking: .orange
        default: .secondary
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "waveform").font(.system(size: 13, weight: .semibold)).foregroundStyle(.green)
                .frame(width: 24, height: 24).background(.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            Text("Transcriber").font(.system(size: 14, weight: .semibold))
            Spacer()
            HStack(spacing: 5) {
                Circle().fill(dot).frame(width: 7, height: 7)
                Text(model.statusTitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }.help(model.statusTitle)
            GearMenu(model: model)
        }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
    }
}

struct LatestCard: View {
    let model: AppModel
    let transcript: Transcript
    let copyShortcut: Bool

    private var name: String { model.person(for: transcript.contactKey)?.name ?? transcript.title }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                KindTag(kind: transcript.kind, duration: transcript.duration)
                Spacer(minLength: 4)
                Text(transcript.date, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(.secondary)
            }
            Text(snippet(transcript.text)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button { model.copyForAgent(ids: [transcript.id]) } label: {
                    Label("Copy for agent", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
                .keyboardShortcut(copyShortcut ? KeyboardShortcut("c", modifiers: .command) : nil)
                if !transcript.beforeIDs.isEmpty, let key = transcript.contactKey {
                    Button("+ \(transcript.beforeIDs.count) \(transcript.beforeIDs.count == 1 ? "note" : "notes") before") {
                        model.openContact(key: key, selected: Set([transcript.id] + transcript.beforeIDs))
                    }.buttonStyle(.link).font(.caption)
                }
                Spacer()
                Button("Open") { model.openTranscript(id: transcript.id) }.buttonStyle(.link).font(.caption)
            }
        }
        .padding(11)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct PersonRow: View {
    let person: Person
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Avatar(name: person.name, key: person.key)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text("\(activity(person)) · \(shortDate(person.date))").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(person.name), \(activity(person))")
    }
}

struct Avatar: View {
    let name: String
    let key: String
    var size: CGFloat = 26
    private static let palette: [Color] = [.purple, .orange, .green, .blue, .pink, .teal]

    private var initials: String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" }).filter { $0.first?.isLetter == true }
        let letters = words.prefix(2).compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? String(name.prefix(2)) : letters.uppercased()
    }

    var body: some View {
        let color = Self.palette[key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % Self.palette.count]
        Text(initials).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size).background(color.gradient, in: Circle())
    }
}

struct KindTag: View {
    let kind: String?
    let duration: Double?

    var body: some View {
        let isCall = kind == "call" || kind == "video_call"
        Text(kindText(kind: kind, duration: duration))
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(isCall ? Color.blue : Color.secondary)
            .background((isCall ? Color.blue : Color.secondary).opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
    }
}

struct SearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
            TextField("Search people", text: $text).textFieldStyle(.plain).font(.system(size: 12))
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct NoticeLine: View {
    let model: AppModel

    var body: some View {
        if let notice = model.notice {
            Label(notice, systemImage: notice.hasPrefix("Copied") ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.caption).foregroundStyle(notice.hasPrefix("Copied") ? Color.green : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 6)
        }
    }
}

func kindText(kind: String?, duration: Double?) -> String {
    let label = switch kind {
    case "call": "Call"
    case "video_call": "Video call"
    default: "Voice note"
    }
    guard let duration, duration > 0 else { return label }
    let seconds = Int(duration.rounded())
    return "\(label) · \(seconds / 60):\(String(format: "%02d", seconds % 60))"
}

func activity(_ person: Person) -> String {
    var parts: [String] = []
    if person.calls > 0 { parts.append(person.calls == 1 ? "1 call" : "\(person.calls) calls") }
    if person.notes > 0 { parts.append(person.notes == 1 ? "1 voice note" : "\(person.notes) voice notes") }
    return parts.joined(separator: " + ")
}

func shortDate(_ date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) { return "today" }
    if calendar.isDateInYesterday(date) { return "yesterday" }
    return date.formatted(.dateTime.month(.abbreviated).day())
}

func snippet(_ text: String) -> String {
    text.replacing(#/\[\d{2}:\d{2}\] /#, with: "").split(whereSeparator: \.isNewline).joined(separator: " ")
}
