import AppKit
import SwiftUI

/// The sheet for one trigger. Nothing changes before Done.
struct TriggerEditor: View {
    static let width: CGFloat = 420

    let model: AppState
    @State var draft: Trigger
    @Environment(\.dismiss) private var dismiss
    private var known: Bool { model.state.options.triggers.contains { $0.id == draft.id } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(tr("이름", "Name"), text: $draft.name, prompt: Text(unnamed.title))
                        .onChange(of: draft.name) { draft.name = String(draft.name.prefix(Trigger.longestName)) }
                }
                Section {
                    condition(.power, $draft.power)
                    condition(.display, $draft.display)
                    apps
                    condition(.hours, Binding(get: { draft.hours != nil }, set: { draft.hours = $0 ? .init() : nil }))
                    if draft.hours != nil { hours }
                } header: {
                    Text(tr("모두 맞으면 켜짐", "On while all of these are met"))
                }
            }
            .formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
            HStack {
                if known {
                    Button(tr("삭제", "Delete"), role: .destructive) { save(nil) }
                }
                Spacer()
                Button(tr("취소", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("완료", "Done")) { save(draft) }.keyboardShortcut(.defaultAction)
                    .disabled(draft.conditions.isEmpty || draft.hours?.valid == false)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: Self.width)
    }

    private var unnamed: Trigger {
        var t = draft
        t.name = ""
        return t
    }

    private func save(_ trigger: Trigger?) {
        var options = model.state.options
        if let i = options.triggers.firstIndex(where: { $0.id == draft.id }) {
            options.triggers.remove(at: i)
            if let trigger { options.triggers.insert(trigger, at: i) }
        } else if let trigger {
            options.triggers.append(trigger)
        }
        dismiss()
        model.perform(.set(options))
    }

    private func condition(_ kind: Trigger.Condition, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { label(kind) }
    }

    private func label(_ kind: Trigger.Condition) -> some View {
        HStack(spacing: 10) {
            Image(systemName: kind.symbol).foregroundStyle(.secondary).frame(width: 24, height: 24)
            Text(kind.title)
        }
    }

    // MARK: Apps

    @ViewBuilder private var apps: some View {
        LabeledContent {
            Button(tr("추가…", "Add…")) {
                let picked = model.pickApps().filter { !draft.apps.contains($0) }
                draft.apps = Array((draft.apps + picked).prefix(Trigger.mostApps))
            }
            .disabled(draft.apps.count >= Trigger.mostApps)
        } label: {
            label(.apps)
        }
        ForEach(draft.apps, id: \.self) { id in
            LabeledContent {
                Button(tr("빼기", "Remove"), systemImage: "minus.circle") { draft.apps.removeAll { $0 == id } }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            } label: {
                HStack(spacing: 8) {
                    if let path = Trigger.path(id) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 18, height: 18)
                    } else {
                        Image(systemName: "app.dashed").frame(width: 18, height: 18)
                    }
                    Text(Trigger.app(id)).lineLimit(1)
                }
                .foregroundStyle(.secondary).padding(.leading, Self.indent)
            }
        }
        if !draft.apps.isEmpty {
            Picker(selection: $draft.inFront) {
                Text(tr("실행 중일 때", "While open")).tag(false)
                Text(tr("맨 앞에 있을 때", "While in front")).tag(true)
            } label: {
                Text(tr("하나라도", "Any of them")).foregroundStyle(.secondary).padding(.leading, Self.indent)
            }
        }
    }
    private static let indent: CGFloat = 34

    // MARK: Hours

    private var hours: some View {
        LabeledContent {
            HStack(spacing: 4) {
                time(\.from)
                Text("–")
                time(\.to)
            }
        } label: {
            HStack(spacing: 3) {
                ForEach(Trigger.Hours.week, id: \.self) { day in
                    let on = draft.hours?.days.contains(day) == true
                    Button {
                        let days = draft.hours?.days ?? []
                        draft.hours?.days = on ? days.filter { $0 != day } : (days + [day]).sorted()
                    } label: {
                        Text(Trigger.Hours.letter(day)).font(.system(size: 11, weight: .medium))
                            .frame(width: 20, height: 20)
                            .foregroundStyle(on ? .black : .primary)
                            .background(Circle().fill(on ? Palette.plain : .primary.opacity(0.09)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    private func time(_ path: WritableKeyPath<Trigger.Hours, Int>) -> some View {
        DatePicker(
            "",
            selection: Binding(
                get: { Trigger.Hours.date(draft.hours?[keyPath: path] ?? 0) },
                set: {
                    let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                    draft.hours?[keyPath: path] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                }), displayedComponents: .hourAndMinute
        )
        .labelsHidden()
    }
}

extension Trigger {
    static func path(_ app: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app)?.path
    }

    static func app(_ id: String) -> String { path(id).map(OtherApps.name) ?? known[id] ?? id }

    /// The line under the name; nil if it would only repeat it.
    var summary: String? {
        let parts = conditions.map { kind -> String in
            switch kind {
            case .power, .display: return kind.title
            case .apps:
                var names: [String] = []
                for name in apps.map(Self.app) where !names.contains(name) { names.append(name) }
                let list =
                    names.count > 3
                    ? tr(
                        "\(names[0]), \(names[1]) 외 \(names.count - 2)개",
                        "\(names[0]), \(names[1]), \(names.count - 2) more")
                    : names.joined(separator: ", ")
                return inFront ? tr("\(list) 맨 앞", "\(list) in front") : list
            case .hours: return hours?.text ?? kind.title
            }
        }
        let text = parts.isEmpty ? tr("조건 없음", "No conditions") : parts.joined(separator: " + ")
        return text == title ? nil : text
    }
}

extension Trigger.Hours {
    /// Monday first.
    static let week = [2, 3, 4, 5, 6, 7, 1]

    static func letter(_ day: Int) -> String {
        String(Array(tr("일월화수목금토", "SMTWTFS"))[(day - 1) % 7])
    }

    static func date(_ minute: Int) -> Date {
        let midnight = Calendar.current.startOfDay(for: Date())
        return Calendar.current.date(byAdding: .minute, value: minute, to: midnight) ?? midnight
    }

    /// “평일 오전 9:00–오후 6:00”.
    var text: String {
        let chosen = Set(days)
        let names: String =
            switch chosen {
            case Set(Self.week): tr("매일", "Every day")
            case [2, 3, 4, 5, 6]: tr("평일", "Weekdays")
            case [1, 7]: tr("주말", "Weekends")
            default:
                Self.week.filter(chosen.contains).map {
                    Language.korean ? Self.letter($0) : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][$0 - 1]
                }.joined(separator: tr("·", ", "))
            }
        guard from != to else { return names }
        return "\(names) \(DaemonStatus.time(Self.date(from)))–\(DaemonStatus.time(Self.date(to)))"
    }
}
