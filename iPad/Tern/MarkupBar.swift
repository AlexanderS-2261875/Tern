import SwiftUI

/// The tools, in a row under the title.
struct MarkupBar: View {
    @Bindable var marks: Marks

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                tools([.write, .select])
                divider
                tools([.highlight, .underline, .strikethrough])
                divider
                tools([.rectangle, .oval, .line, .arrow])
                divider
                tools([.text, .note])
                divider
                tools([.eraser])
                if marks.tool != .write, marks.tool != .select, marks.tool != .eraser {
                    divider
                    colors
                    if marks.tool.hasWidth { widths }
                }
                if let selected = marks.selected {
                    divider
                    if marks.canEdit(selected) { button("Edit Text", "character.cursor.ibeam") { marks.editSelected() } }
                    button("Delete", "trash") { marks.remove([selected]) }
                }
            }
            .padding(.horizontal, 12)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .defaultScrollAnchor(.leading, for: .alignment)
        .frame(height: 48)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func tools(_ tools: [Marks.Tool]) -> some View {
        ForEach(tools) { tool in
            let isOn = marks.tool == tool
            button(tool.title, tool.symbol) { marks.choose(tool) }
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .background(isOn ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 9))
                .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 18)).frame(width: 42, height: 40).contentShape(.rect) }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .help(title)
            .accessibilityLabel(title)
    }

    private var divider: some View { Divider().frame(height: 22).padding(.horizontal, 5) }

    private var colors: some View {
        let isMarkup = marks.tool.usesMarkupColors
        let list = isMarkup ? Marks.markupColors : Marks.inkColors
        return ForEach(Array(list.enumerated()), id: \.offset) { index, item in
            let isOn = index == (isMarkup ? marks.markupColor : marks.inkColor)
            Button { if isMarkup { marks.markupColor = index } else { marks.inkColor = index } } label: {
                Circle().fill(Color(item.color)).frame(width: 22, height: 22)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.25)) }
                    .padding(4)
                    .overlay { if isOn { Circle().strokeBorder(.tint, lineWidth: 2) } }
                    .frame(width: 36, height: 40).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.name)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }

    private var widths: some View {
        Menu {
            Picker("Line Width", selection: $marks.width) {
                ForEach(Marks.widths, id: \.width) { Text($0.name).tag($0.width) }
            }
        } label: {
            Image(systemName: "lineweight").font(.system(size: 18)).frame(width: 42, height: 40).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Line Width")
    }
}

/// Writes the text of a text box or a note.
struct TypingSheet: View {
    let typing: Marks.Typing
    let done: (String) -> Void
    @State private var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(typing: Marks.Typing, done: @escaping (String) -> Void) {
        (self.typing, self.done) = (typing, done)
        _text = State(initialValue: typing.isNew ? "" : typing.mark.annotation.contents ?? "")
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .focused($isFocused)
                .padding()
                .navigationTitle(typing.isNote ? "Note" : "Text Box")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { done(text) } }
                }
        }
        .presentationDetents([.medium])
        .onAppear { isFocused = true }
    }
}
