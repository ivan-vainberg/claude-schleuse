import SwiftUI
import Foundation
import AppKit

/// Draws the small, local SVG vocabulary as vector paths. No web view or bitmap conversion.
struct SVGIcon: View {
    let name: String
    var color: Color = .primary
    var size: CGFloat = 20

    var body: some View {
        Canvas { context, dimensions in
            let scale = min(dimensions.width, dimensions.height) / 24
            for item in SVGReader.read(name) {
                let path = item.path.applying(CGAffineTransform(scaleX: scale, y: scale))
                if item.fill { context.fill(path, with: .color(color)) }
                if item.stroke {
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: item.width * scale, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct SVGPrimitive {
    let path: Path
    let fill: Bool
    let stroke: Bool
    let width: CGFloat
}

final class SVGReader: NSObject, XMLParserDelegate {
    var items: [SVGPrimitive] = []

    static func menuBarImage(size: CGFloat = 20, color: NSColor = .black, template: Bool = true) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: rect.width / 24, y: -rect.height / 24)
            context.setFillColor(color.cgColor)
            context.setStrokeColor(color.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for item in read("mark") {
                context.setLineWidth(item.width)
                context.addPath(item.path.cgPath)
                context.drawPath(using: item.fill && item.stroke ? .fillStroke : item.fill ? .fill : .stroke)
            }
            return true
        }
        image.isTemplate = template
        return image
    }

    static func read(_ name: String) -> [SVGPrimitive] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Icons"),
              let parser = XMLParser(contentsOf: url) else { return [] }
        let reader = SVGReader()
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else { return [] }
        return reader.items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes a: [String: String]) {
        func number(_ key: String) -> CGFloat { CGFloat(Double(a[key] ?? "0") ?? 0) }
        var path = Path()
        switch elementName {
        case "circle":
            let r = number("r")
            path.addEllipse(in: CGRect(x: number("cx") - r, y: number("cy") - r, width: r * 2, height: r * 2))
        case "polyline", "polygon":
            let points = (a["points"] ?? "").split { $0 == "," || $0.isWhitespace }.compactMap { Double($0) }
            guard points.count >= 4, points.count.isMultiple(of: 2) else { return }
            path.move(to: CGPoint(x: points[0], y: points[1]))
            for i in stride(from: 2, to: points.count, by: 2) { path.addLine(to: CGPoint(x: points[i], y: points[i + 1])) }
            if elementName == "polygon" { path.closeSubpath() }
        default: return
        }
        items.append(SVGPrimitive(path: path, fill: a["fill"] != "none", stroke: a["stroke"] != nil && a["stroke"] != "none", width: number("stroke-width")))
    }
}
