#if os(macOS)
import Meridian
import SwiftUI

/// Live 256×256 output preview pane with channel selector pills and a 2×2 seamless tiling toggle.
struct TextureGraphPreviewPane: View {
    @ObservedObject var state: TextureGraphEditorState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Preview").panelHeading()
                if state.isRenderingPreview {
                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                } else if let img = state.previewImages[state.previewChannel] {
                    Text("\(img.width)×\(img.height)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(Ink.muted)
                }
                Spacer()
                Button {
                    state.tilePreview.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 10))
                        Text("2×2 Tile").font(.system(size: 10, weight: .medium))
                    }
                    .padding(.horizontal, 7).frame(height: 22)
                    .foregroundStyle(state.tilePreview ? Ink.inset : Ink.muted)
                    .background(state.tilePreview ? Ink.mint : Ink.raised, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(state.tilePreview ? Ink.mint : Ink.border))
                }
                .buttonStyle(.plain)
                .help("Repeat the output 2×2 to inspect seamless tiling")
            }

            let channels = state.previewChannels
            if !channels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(channels, id: \.self) { channel in
                            let active = state.previewChannel == channel
                            let tone = TextureGraphCatalog.wireTone(forGraphOutput: channel).color
                            Button {
                                state.previewChannel = channel
                            } label: {
                                Text(channel)
                                    .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                                    .padding(.horizontal, 6).frame(height: 20)
                                    .foregroundStyle(active ? Ink.inset : Ink.text)
                                    .background(active ? tone : Ink.raised, in: RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(active ? tone : Ink.border))
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }

            ZStack {
                PreviewCheckerboard(cell: 10)
                if let image = state.previewImages[state.previewChannel] {
                    if state.tilePreview {
                        VStack(spacing: 0) {
                            HStack(spacing: 0) { tile(image); tile(image) }
                            HStack(spacing: 0) { tile(image); tile(image) }
                        }
                    } else {
                        tile(image)
                    }
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "photo").font(.system(size: 18)).foregroundStyle(Ink.muted.opacity(0.6))
                        Text(channels.isEmpty ? "Connect an output to preview" : "Rendering…")
                            .font(.system(size: 10.5)).foregroundStyle(Ink.muted)
                    }
                }
                if state.validationError != nil {
                    VStack {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9))
                            Text("Preview paused").font(.system(size: 9.5, weight: .semibold))
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .foregroundStyle(.white)
                        .background(Color(red: 0.78, green: 0.22, blue: 0.22).opacity(0.9), in: Capsule())
                        Spacer()
                    }.padding(6)
                }
            }
            .frame(width: 244, height: 244)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.14)))
            .frame(maxWidth: .infinity)
        }
        .padding(12)
        .background(Ink.inset.opacity(0.5))
    }

    private func tile(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1.0)
            .interpolation(.high)
            .resizable()
            .scaledToFill()
            .clipped()
    }
}

private struct PreviewCheckerboard: View {
    let cell: CGFloat
    var body: some View {
        Canvas { context, size in
            let dark = Color(red: 0.11, green: 0.12, blue: 0.14)
            let light = Color(red: 0.16, green: 0.18, blue: 0.20)
            let cols = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            for r in 0..<rows {
                for c in 0..<cols {
                    context.fill(Path(CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell)),
                                 with: .color((r + c).isMultiple(of: 2) ? dark : light))
                }
            }
        }
    }
}
#endif
