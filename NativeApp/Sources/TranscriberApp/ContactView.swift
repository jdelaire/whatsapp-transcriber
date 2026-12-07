import SwiftUI
import TranscriberCore

struct ContactView: View {
    @Bindable var model: AppModel
    let key: String

    private var person: Person? { model.person(for: key) }
    private var name: String { person?.name ?? "Messages" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Button { model.route = .inbox } label: { Image(systemName: "chevron.left").frame(width: 22, height: 26) }
                    .buttonStyle(.plain).accessibilityLabel("Back to people")
                Avatar(name: name, key: key, size: 24)
                Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer()
                Text(model.contactMessages.count == 1 ? "1 message" : "\(model.contactMessages.count) messages")
                    .font(.caption2).foregroundStyle(.secondary)
            }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            Divider()
            if model.contactLoading && model.contactMessages.isEmpty {
                ProgressView().controlSize(.small).padding(24)
            } else if let error = model.contactError {
                VStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button("Retry") { model.openContact(key: key, selected: model.contactSelection) }.controlSize(.small)
                }.padding(24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.contactMessages) { message in
                            MessageRow(message: message, selected: model.contactSelection.contains(message.id),
                                       toggle: { toggle(message.id) }, open: { model.openTranscript(id: message.id) })
                            Divider()
                        }
                    }
                }.frame(maxHeight: 420).fixedSize(horizontal: false, vertical: true)
            }
            NoticeLine(model: model)
            if !model.contactSelection.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    Text("\(model.contactSelection.count) selected").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if model.contactSelection.count < model.contactMessages.count {
                        Button("Select all") { model.contactSelection = Set(model.contactMessages.map(\.id)) }
                    } else {
                        Button("Clear") { model.contactSelection = [] }
                    }
                    Button {
                        model.copyForAgent(ids: model.contactMessages.map(\.id).filter(model.contactSelection.contains))
                    } label: {
                        Label("Copy \(model.contactSelection.count)", systemImage: "doc.on.doc")
                    }.buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(.background.secondary)
            }
        }
    }

    private func toggle(_ id: String) {
        if model.contactSelection.contains(id) { model.contactSelection.remove(id) } else { model.contactSelection.insert(id) }
    }
}

struct MessageRow: View {
    let message: ContactMessage
    let selected: Bool
    let toggle: () -> Void
    let open: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: toggle) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15)).foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selected ? "Deselect" : "Select")
            Button(action: open) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        KindTag(kind: message.kind, duration: message.duration)
                        Spacer()
                        Text(messageDate(message.date)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(snippet(message.snippet)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
    }
}

func messageDate(_ date: Date) -> String {
    let time = date.formatted(.dateTime.hour().minute())
    let calendar = Calendar.current
    if calendar.isDateInToday(date) { return time }
    if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
    return "\(date.formatted(.dateTime.month(.abbreviated).day())), \(time)"
}
