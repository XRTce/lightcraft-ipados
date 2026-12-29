import LightCraftBridge
import SwiftUI

struct LensBlurSection: View {
    let editor: EditorModel
    let develop: Develop
    let edits: Edits
    /// The model that finds subjects is part of this build and installed.
    @State private var findsSubjects = false
    private var library: LibraryModel { editor.library }

    private nonisolated struct MaskModel: Decodable, Sendable { let available: Bool; let installed: Bool }

    var body: some View {
        @Bindable var adjust = editor.adjust
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Lens Blur", isOn: Binding { edits.blursLens } set: { library.run(.lensBlur($0)) }).font(.subheadline).frame(minHeight: Design.row)
            if edits.blursLens {
                ControlList(editor: editor, develop: develop, section: .lensBlur)
                PanelRow(title: "Shape of Lights") {
                    Picker("Shape of Lights", selection: Binding { edits.bokeh } set: { library.run(.bokeh($0)) }) {
                        Text("Circle").tag("circle")
                        Text("Bubble").tag("bubble")
                        Text("Five Blades").tag("blades5")
                        Text("Ring").tag("ring")
                        Text("Cat's Eye").tag("catEye")
                    }
                    .labelsHidden()
                }
                PanelRow(title: "In Focus") {
                    Picker("In Focus", selection: Binding { edits.focusMask } set: { library.run(.focus(on: $0)) }) {
                        Text("Subject").tag(Int?.none)
                        ForEach(edits.masks) { Text(verbatim: translated($0.name)).tag(Int?.some($0.id)) }
                    }
                    .labelsHidden()
                }
                if findsSubjects { Button("Find Subject", systemImage: "person.and.background.dotted") { library.run(.findSubject) }.frame(minHeight: Design.row) }
                PartTitle("Refine with a Brush")
                HStack {
                    AimButton(editor: editor, aim: .blurBrush(sharp: true), title: "Paint Sharp", symbol: "scope")
                    AimButton(editor: editor, aim: .blurBrush(sharp: false), title: "Paint Blur", symbol: "drop")
                    Toggle("Erase", systemImage: "eraser", isOn: $adjust.erasesBlur).toggleStyle(.button).labelStyle(.iconOnly)
                    Spacer()
                    Button("Clear") { library.run(.resetBlurBrush) }.font(.subheadline)
                }
                .frame(minHeight: Design.row)
                ValueSlider(title: String(localized: "Brush Size"), value: adjust.blurBrushSize * 100, range: 0.5...20, neutral: 3, step: 0.1, decimals: 1) {
                    editor.adjust.blurBrushSize = $0 / 100
                }
            }
        }
        .task { findsSubjects = await library.ask(.maskModel, as: MaskModel.self).map { $0.available && $0.installed } ?? false }
    }
}
