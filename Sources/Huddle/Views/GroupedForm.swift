import SwiftUI

// Forms as System Settings has them: rows in rounded boxes, a line between them, each with its
// name on the left and its control on the right. The system's own from macOS 13
// (`formStyle(.grouped)`). macOS 12 has no such form: its `Form` stacks what it's given, with no
// margins, boxes or lines, so there these draw them, to macOS 13's measures.

/// A form in groups (`GroupedSection`).
struct GroupedForm<Content: View>: View {
    /// Whether it's given a height, and scrolls where there's more in it than fits, rather than
    /// being as tall as what it holds. (macOS 13's own does either by itself.)
    var scrolls = false
    @ViewBuilder let content: Content

    private static var margin: CGFloat { 20 }

    var body: some View {
        if #available(macOS 13.0, *) {
            Form { content }
                .formStyle(.grouped)
        } else if scrolls {
            ScrollView { groups(.scrolling) }
        } else {
            groups(.fitting)
        }
    }

    private func groups(_ kind: GroupedFormKind) -> some View {
        VStack(alignment: .leading, spacing: 20) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.margin)
            .toggleStyle(GroupedToggleStyle())
            .environment(\.groupedForm, kind)
    }
}

/// How the form a view is in was drawn by `GroupedForm`, on macOS 12.
enum GroupedFormKind { case fitting, scrolling }

extension EnvironmentValues {
    /// Set on macOS 12 in a `GroupedForm`; nil outside one, and from macOS 13.
    @Entry var groupedForm: GroupedFormKind? = nil
}

/// A group of rows in a `GroupedForm`, with a heading over them and a note under them if given.
struct GroupedSection<Header: View, Content: View, Footer: View>: View {
    let content: Content
    let header: Header
    let footer: Footer

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        if #available(macOS 13.0, *) {
            Section { content } header: { header } footer: { footer }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                header
                    .font(.headline)
                    .padding(.leading, GroupedRows.inset)
                _VariadicView.Tree(GroupedRowsRoot()) { content }
                footer
            }
        }
    }
}

extension GroupedSection where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}

extension GroupedSection where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

extension GroupedSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension GroupedSection where Header == Text, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

/// Takes a group's rows apart, however they were made (several in one view, a `ForEach`, one
/// that comes and goes), for the box to put its lines between them.
private struct GroupedRowsRoot: _VariadicView_UnaryViewRoot {
    func body(children: _VariadicView.Children) -> some View { GroupedRows(rows: children) }
}

private struct GroupedRows: View {
    /// Around each row, and at each end of the lines between them.
    static let inset: CGFloat = 10

    let rows: _VariadicView.Children
    @Environment(\.groupedForm) private var form
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if !rows.isEmpty {
            Group {
                // Only those in sight, in a form that scrolls: an account can have hundreds of devices.
                if form == .scrolling {
                    LazyVStack(spacing: 0) { boxed }
                } else {
                    VStack(spacing: 0) { boxed }
                }
            }
            .background(box.fill(Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.02)))
            .overlay {
                box.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.07))
                    .allowsHitTesting(false)
            }
        }
    }

    private var box: RoundedRectangle { RoundedRectangle(cornerRadius: 6, style: .continuous) }

    private var boxed: some View {
        ForEach(rows) { row in
            VStack(spacing: 0) {
                if row.id != rows.first?.id {
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                        .frame(height: 1)
                        .padding(.horizontal, Self.inset)
                }
                row
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Self.inset)
            }
        }
    }
}

/// A row's name, and lines about it under it, smaller and fainter, from the texts given for its
/// label, as macOS 13's form draws a control's.
private struct GroupedLabel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View { _VariadicView.Tree(Root()) { content } }

    private struct Root: _VariadicView_UnaryViewRoot {
        func body(children: _VariadicView.Children) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(children) { line in
                    if line.id == children.first?.id {
                        line
                    } else {
                        line
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// A switch at the end of its row, as small as macOS 13 has them there.
private struct GroupedToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            GroupedLabel { configuration.label }
                // The switch says it.
                .accessibilityHidden(true)
            Spacer(minLength: 8)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}

/// A choice in a `GroupedForm`: a pop-up at the end of its row; or, `stacked`, for radio buttons,
/// under its name. A picker like any other outside one (in a menu).
struct GroupedPicker<Selection: Hashable, Options: View, Label: View>: View {
    let selection: Binding<Selection>
    var stacked = false
    @ViewBuilder let options: Options
    @ViewBuilder let label: Label
    @Environment(\.groupedForm) private var form

    var body: some View {
        if form == nil {
            picker
        } else if stacked {
            VStack(alignment: .leading, spacing: 5) {
                GroupedLabel { label }
                    .accessibilityHidden(true)
                unlabelledPicker
            }
        } else {
            HStack(spacing: 12) {
                GroupedLabel { label }
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                unlabelledPicker
                    .fixedSize()
            }
        }
    }

    private var unlabelledPicker: some View {
        picker
            .labelsHidden()
            // Its menu's items are toggles to SwiftUI: drawn as the form's switches, each came out
            // as two, neither of them to be chosen.
            .toggleStyle(.automatic)
    }

    private var picker: some View {
        Picker(selection: selection) { options } label: { label }
    }
}

/// A field in a `GroupedForm`: its name on the left, and what's typed on the right.
struct GroupedTextField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    var isFocused: FocusState<Bool>.Binding?
    @Environment(\.groupedForm) private var form

    init(_ title: String, text: Binding<String>, prompt: String, isFocused: FocusState<Bool>.Binding? = nil) {
        self.title = title
        _text = text
        self.prompt = prompt
        self.isFocused = isFocused
    }

    var body: some View {
        if form == nil {
            field
        } else {
            HStack(spacing: 12) {
                Text(title)
                    .accessibilityHidden(true)
                field
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    @ViewBuilder private var field: some View {
        let field = TextField(title, text: $text, prompt: Text(prompt))
        if let isFocused { field.focused(isFocused) } else { field }
    }
}
