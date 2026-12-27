#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import UniformTypeIdentifiers

/// A draft processor is local until the cube is parsed and pinned. Authoring
/// commits one graph update, so image input changes share normal grade undo.
struct PlateColorInspector: View {
    @ObservedObject var editor: Editor
    let node: CompositeNode
    let commit: (InputColorSpace?, OCIOBake?) -> Void
    @State private var config = ""
    @State private var input = ""
    @State private var output = ""
    @State private var outputSpace = SceneColorSpace.acescg

    var body: some View {
        Picker("Input", selection: Binding<InputColorSpace?>(
            get: { node.ocio == nil ? node.inputColor ?? .linearRec709 : nil },
            set: { next in
                guard let next else { return }
                commit(next == .linearRec709 ? nil : next, nil)
            }
        )) {
            ForEach(InputColorSpace.allCases, id: \.self) { space in
                Text(space.title).tag(InputColorSpace?.some(space))
            }
            if node.ocio != nil { Text("OpenColorIO bake").tag(InputColorSpace?.none) }
        }
        if let bake = node.ocio {
            Text("\(bake.config) · \(bake.input) → \(bake.output) (\(bake.outputSpace.title))")
            Text("\(bake.path) · \(bake.digest.prefix(12))…").font(.caption.monospaced()).help(bake.digest)
        }
        DisclosureGroup("Import OpenColorIO bake") {
            Text(OCIOBake.capabilities)
                .foregroundStyle(Ink.muted).font(.caption).fixedSize(horizontal: false, vertical: true)
            TextField("Config ID / version", text: $config)
            TextField("Input space in config", text: $input)
            TextField("Output space in config", text: $output)
            Picker("Linear result", selection: $outputSpace) {
                ForEach(SceneColorSpace.allCases, id: \.self) { space in Text(space.title).tag(space) }
            }
            Button("Import baked .cube…", action: choose)
        }
        .onChange(of: node.ocio, initial: true) { _, bake in
            guard let bake else { return }
            config = bake.config
            input = bake.input
            output = bake.output
            outputSpace = bake.outputSpace
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = editor.root
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let path = try CompositorOperations.relativeLUTPath(url: url, root: editor.root, validate: false)
            let bake = try OCIOBake.importing(path, root: editor.root, config: config, input: input,
                                               output: output, outputSpace: outputSpace)
            commit(nil, bake)
        } catch {
            editor.report(error)
        }
    }
}
#endif
