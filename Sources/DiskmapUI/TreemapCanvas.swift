import DiskmapCore
import SwiftUI

/// Draws a layout. Equatable on the layout's identity, so hover and selection changes never redraw it.
public struct TreemapCanvas: View, Equatable {
    let layout: TreemapLayout
    let scheme: ColorScheme

    public init(layout: TreemapLayout, scheme: ColorScheme) {
        self.layout = layout
        self.scheme = scheme
    }

    nonisolated public static func == (a: Self, b: Self) -> Bool {
        a.layout === b.layout && a.scheme == b.scheme
    }

    public var body: some View {
        Canvas { context, _ in
            for tile in layout.tiles { draw(tile, in: context) }
        }
    }

    private func draw(_ tile: Tile, in context: GraphicsContext) {
        let rect = tile.rect.insetBy(dx: 0.5, dy: 0.5)
        guard rect.width >= 1, rect.height >= 1 else { return }
        let shape = Path(roundedRect: rect, cornerRadius: min(3, rect.width / 4, rect.height / 4))
        let fits = rect.width >= 44 && rect.height >= 18
        switch tile.content {
        case .node(let node) where node.kind == .directory && tile.category == nil:
            context.fill(shape, with: .color(Palette.folder(depth: tile.depth, scheme)))
            context.stroke(shape, with: .color(Palette.edge(scheme)), lineWidth: 0.5)
            if tile.hasHeader {
                label("\(node.name)  \(Format.bytes(node.size))", at: rect, in: context, weight: .semibold)
            }
        case .node(let node):
            context.fill(shape, with: .color(Palette.file(tile.category, scheme)))
            if fits {
                label(node.name, at: rect, in: context)
                if rect.height >= 32 { label(Format.bytes(node.size), at: rect.offsetBy(dx: 0, dy: 13), in: context, secondary: true) }
            }
        case .rest(let count, _):
            context.fill(shape, with: .color(Palette.rest(scheme)))
            if fits { label("\(count) more", at: rect, in: context, secondary: true) }
        }
    }

    private func label(_ text: String, at rect: CGRect, in context: GraphicsContext, weight: Font.Weight = .regular, secondary: Bool = false) {
        var clipped = context
        clipped.clip(to: Path(rect.insetBy(dx: 3, dy: 1)))
        clipped.draw(Text(text).font(.system(size: 10, weight: weight)).foregroundStyle(Palette.text(scheme).opacity(secondary ? 0.6 : 0.9)),
                     at: CGPoint(x: rect.minX + 4, y: rect.minY + 2), anchor: .topLeading)
    }
}

enum Palette {
    static func file(_ category: FileCategory?, _ scheme: ColorScheme) -> Color {
        let hue: Double
        switch category {
        case .video: hue = 0.74
        case .audio: hue = 0.92
        case .image: hue = 0.07
        case .archive: hue = 0.14
        case .code: hue = 0.36
        case .app: hue = 0.60
        case .document: hue = 0.50
        case .other, nil: return scheme == .dark ? Color(white: 0.36) : Color(white: 0.80)
        }
        return scheme == .dark
            ? Color(hue: hue, saturation: 0.45, brightness: 0.52)
            : Color(hue: hue, saturation: 0.32, brightness: 0.90)
    }

    static func folder(depth: Int, _ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: min(0.13 + 0.035 * Double(depth), 0.3)) : Color(white: max(0.97 - 0.03 * Double(depth), 0.82))
    }

    static func rest(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(white: 0.25) : Color(white: 0.88) }
    static func edge(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(white: 0.4) : Color(white: 0.7) }
    static func text(_ scheme: ColorScheme) -> Color { scheme == .dark ? .white : .black }
}
