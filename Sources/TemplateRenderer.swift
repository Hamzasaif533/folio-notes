import UIKit
import CoreText

/// Builds the page background (lines, grid, dots) as vector paths so it can be
/// re-rendered sharply at any zoom level, in thumbnails and in PDF export.
enum TemplateRenderer {
    static let pageSize = CGSize(width: 800, height: 1131)

    struct Layer {
        var path: CGPath
        var color: UIColor
        var lineWidth: CGFloat
        var filled: Bool
    }

    /// Page backgrounds at 100%, kept so zooming (which redraws the lines at the new size) doesn't
    /// build them again; planner pages have hundreds of printed numbers.
    private static var cache: [String: [Layer]] = [:]
    private static let cacheLock = NSLock()

    static func layers(template: PageTemplate, paper: PaperColor, scale z: CGFloat = 1,
                       size: CGSize = pageSize, spacing: CGFloat = 1) -> [Layer] {
        let key = "\(template.rawValue)|\(paper.rawValue)|\(size.width)x\(size.height)|\(spacing)"
        cacheLock.lock()
        var base = cache[key]
        cacheLock.unlock()
        if base == nil {
            let made = baseLayers(template: template, paper: paper, size: size, spacing: spacing)
            cacheLock.lock()
            if cache.count > 40 { cache.removeAll() }
            cache[key] = made
            cacheLock.unlock()
            base = made
        }
        guard z != 1 else { return base ?? [] }
        var t = CGAffineTransform(scaleX: z, y: z)
        return (base ?? []).compactMap { l in
            guard let p = l.path.copy(using: &t) else { return nil }
            return Layer(path: p, color: l.color, lineWidth: max(0.4, l.lineWidth * z), filled: l.filled)
        }
    }

    private static func baseLayers(template: PageTemplate, paper: PaperColor,
                                   size: CGSize, spacing: CGFloat) -> [Layer] {
        let z: CGFloat = 1
        // Line spacing: 1 is normal; kept sensible so a page never fills with lines.
        let sp = min(max(spacing, 0.5), 2.5)
        let w = size.width
        let h = size.height
        var result: [Layer] = []

        func add(_ path: CGMutablePath, color: UIColor, width: CGFloat, filled: Bool = false) {
            var t = CGAffineTransform(scaleX: z, y: z)
            if let scaled = path.copy(using: &t) {
                result.append(Layer(path: scaled, color: color, lineWidth: max(0.4, width * z), filled: filled))
            }
        }

        func ruled(spacing: CGFloat, top: CGFloat, bottom: CGFloat, fromX: CGFloat = 0) {
            let p = CGMutablePath()
            var y = top
            while y <= h - bottom {
                p.move(to: CGPoint(x: fromX, y: y))
                p.addLine(to: CGPoint(x: w, y: y))
                y += spacing
            }
            add(p, color: paper.lineColor, width: 1)
        }

        func vertical(x: CGFloat, from y0: CGFloat, to y1: CGFloat, color: UIColor, width: CGFloat) {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: x, y: y0))
            p.addLine(to: CGPoint(x: x, y: y1))
            add(p, color: color, width: width)
        }

        func horizontal(y: CGFloat, color: UIColor, width: CGFloat) {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: w, y: y))
            add(p, color: color, width: width)
        }

        /// Printed words, as outlines, so they're as sharp as the lines at any zoom and in PDFs.
        func label(_ text: String, x: CGFloat, baseline y: CGFloat, size: CGFloat, bold: Bool = false,
                   color: UIColor? = nil, center: Bool = false, right: Bool = false) {
            let p = Self.textPath(text, size: size, bold: bold)
            let width = p.boundingBoxOfPath.isNull ? 0 : p.boundingBoxOfPath.maxX
            let x0 = center ? x - width / 2 : (right ? x - width : x)
            var t = CGAffineTransform(translationX: x0, y: y)
            if let moved = p.copy(using: &t) {
                let m = CGMutablePath()
                m.addPath(moved)
                add(m, color: color ?? paper.labelColor, width: 0, filled: true)
            }
        }

        func box(_ r: CGRect, color: UIColor, width lw: CGFloat, radius: CGFloat = 0) {
            let p = CGMutablePath()
            if radius > 0 { p.addRoundedRect(in: r, cornerWidth: radius, cornerHeight: radius) } else { p.addRect(r) }
            add(p, color: color, width: lw)
        }

        /// Lines across a box, `step` apart.
        func linesIn(_ r: CGRect, step: CGFloat, from top: CGFloat) {
            let p = CGMutablePath()
            var y = r.minY + top
            while y <= r.maxY - step * 0.4 {
                p.move(to: CGPoint(x: r.minX + 10, y: y))
                p.addLine(to: CGPoint(x: r.maxX - 10, y: y))
                y += step
            }
            add(p, color: paper.lineColor, width: 0.8)
        }

        switch template {
        case .blank:
            break
        case .engineering:
            // Graph paper for engineering: a fine 5 mm-style grid with every fifth line bold.
            let step: CGFloat = 16 * sp
            let fine = CGMutablePath(), bold = CGMutablePath()
            var i = 1
            var x: CGFloat = step
            while x < w {
                let p = i % 5 == 0 ? bold : fine
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h))
                x += step; i += 1
            }
            i = 1
            var y: CGFloat = step
            while y < h {
                let p = i % 5 == 0 ? bold : fine
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y))
                y += step; i += 1
            }
            add(fine, color: paper.lineColor.withAlphaComponent(0.55), width: 0.5)
            add(bold, color: paper.boldLineColor.withAlphaComponent(0.85), width: 1)
        case .drawingSheet:
            // A technical drawing sheet: border, a faint grid to draw on, and a title block.
            let m: CGFloat = 28
            let frame = CGRect(x: m, y: m, width: w - m * 2, height: h - m * 2)
            let grid = CGMutablePath()
            let step: CGFloat = 20 * sp
            var x = frame.minX + step
            while x < frame.maxX { grid.move(to: CGPoint(x: x, y: frame.minY)); grid.addLine(to: CGPoint(x: x, y: frame.maxY)); x += step }
            var y = frame.minY + step
            while y < frame.maxY { grid.move(to: CGPoint(x: frame.minX, y: y)); grid.addLine(to: CGPoint(x: frame.maxX, y: y)); y += step }
            add(grid, color: paper.lineColor.withAlphaComponent(0.4), width: 0.5)
            box(frame, color: paper.boldLineColor, width: 2.2)
            let tbW: CGFloat = min(360, frame.width * 0.55), tbH: CGFloat = 96
            let tb = CGRect(x: frame.maxX - tbW, y: frame.maxY - tbH, width: tbW, height: tbH)
            box(tb, color: paper.boldLineColor, width: 1.6)
            let rows = CGMutablePath()
            rows.move(to: CGPoint(x: tb.minX, y: tb.minY + 40)); rows.addLine(to: CGPoint(x: tb.maxX, y: tb.minY + 40))
            rows.move(to: CGPoint(x: tb.minX, y: tb.minY + 68)); rows.addLine(to: CGPoint(x: tb.maxX, y: tb.minY + 68))
            rows.move(to: CGPoint(x: tb.minX + tbW * 0.5, y: tb.minY + 40)); rows.addLine(to: CGPoint(x: tb.minX + tbW * 0.5, y: tb.maxY))
            add(rows, color: paper.boldLineColor, width: 1)
            label("TITLE", x: tb.minX + 8, baseline: tb.minY + 13, size: 8, bold: true)
            label("DRAWN BY", x: tb.minX + 8, baseline: tb.minY + 50, size: 8, bold: true)
            label("DATE", x: tb.minX + tbW * 0.5 + 8, baseline: tb.minY + 50, size: 8, bold: true)
            label("SCALE", x: tb.minX + 8, baseline: tb.minY + 78, size: 8, bold: true)
            label("SHEET", x: tb.minX + tbW * 0.5 + 8, baseline: tb.minY + 78, size: 8, bold: true)
        case .isometric:
            // Dots on a triangular grid, for drawing 3D shapes.
            let p = CGMutablePath()
            let step: CGFloat = 26 * sp
            let rowH = step * sqrt(3) / 2
            let r: CGFloat = 1.5
            var row = 0
            var y: CGFloat = rowH
            while y < h {
                var x: CGFloat = row % 2 == 0 ? step / 2 : step
                while x < w {
                    p.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                    x += step
                }
                y += rowH; row += 1
            }
            add(p, color: paper.lineColor, width: 0, filled: true)
        case .weeklyPlanner:
            let m: CGFloat = 36, gap: CGFloat = 14, top: CGFloat = 104
            label("Week of", x: m, baseline: 62, size: 22, bold: true, color: paper.boldLineColor)
            let under = CGMutablePath()
            under.move(to: CGPoint(x: m + 108, y: 66)); under.addLine(to: CGPoint(x: w - m, y: 66))
            add(under, color: paper.lineColor, width: 1)
            let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "Notes"]
            let colW = (w - m * 2 - gap) / 2
            let rowH = (h - top - m - gap * 3) / 4
            for (i, d) in days.enumerated() {
                let col = CGFloat(i / 4), row = CGFloat(i % 4)
                let r = CGRect(x: m + col * (colW + gap), y: top + row * (rowH + gap), width: colW, height: rowH)
                box(r, color: paper.boldLineColor.withAlphaComponent(0.8), width: 1.2, radius: 10)
                label(d, x: r.minX + 12, baseline: r.minY + 24, size: 13, bold: true)
                linesIn(r, step: 28 * sp, from: 36 + 28 * sp)
            }
        case .termPlanner:
            // The 2026–27 academic year at a glance: September 2026 to August 2027.
            let m: CGFloat = 30
            label("2026 – 27", x: w / 2, baseline: 58, size: 26, bold: true, color: paper.boldLineColor, center: true)
            label("Academic year planner", x: w / 2, baseline: 80, size: 11, center: true)
            let top: CGFloat = 100, gap: CGFloat = 12
            let cw = (w - m * 2 - gap * 2) / 3
            let ch = (h - top - m - gap * 3) / 4
            var cal = Calendar(identifier: .gregorian)
            cal.firstWeekday = 1
            let names = ["January", "February", "March", "April", "May", "June", "July", "August",
                         "September", "October", "November", "December"]
            for k in 0..<12 {
                let month = (8 + k) % 12 + 1, year = k < 4 ? 2026 : 2027
                let r = CGRect(x: m + CGFloat(k % 3) * (cw + gap), y: top + CGFloat(k / 3) * (ch + gap), width: cw, height: ch)
                box(r, color: paper.boldLineColor.withAlphaComponent(0.7), width: 1, radius: 8)
                label("\(names[month - 1]) \(year)", x: r.minX + 10, baseline: r.minY + 20, size: 11, bold: true,
                      color: paper.boldLineColor)
                let cell = (r.width - 16) / 7
                for (j, d) in ["S", "M", "T", "W", "T", "F", "S"].enumerated() {
                    label(d, x: r.minX + 8 + cell * (CGFloat(j) + 0.5), baseline: r.minY + 38, size: 7.5, bold: true, center: true)
                }
                guard let first = cal.date(from: DateComponents(year: year, month: month, day: 1)),
                      let days = cal.range(of: .day, in: .month, for: first)?.count else { continue }
                let offset = cal.component(.weekday, from: first) - 1
                let rowH = (r.height - 48) / 6
                for day in 1...days {
                    let idx = offset + day - 1
                    let cx = r.minX + 8 + cell * (CGFloat(idx % 7) + 0.5)
                    let cy = r.minY + 44 + rowH * (CGFloat(idx / 7) + 0.72)
                    label("\(day)", x: cx, baseline: cy, size: 8, center: true, color: paper.labelColor.withAlphaComponent(0.85))
                }
            }
        case .todo:
            let m: CGFloat = 48
            label("To Do", x: m, baseline: 70, size: 24, bold: true, color: paper.boldLineColor)
            let step = 40 * sp
            var y: CGFloat = 120
            let lines = CGMutablePath(), boxes = CGMutablePath()
            while y <= h - 50 {
                boxes.addRoundedRect(in: CGRect(x: m, y: y - 22, width: 18, height: 18), cornerWidth: 4, cornerHeight: 4)
                lines.move(to: CGPoint(x: m + 30, y: y)); lines.addLine(to: CGPoint(x: w - m, y: y))
                y += step
            }
            add(lines, color: paper.lineColor, width: 1)
            add(boxes, color: paper.boldLineColor, width: 1.3)
        case .music:
            // Staves of five lines.
            let m: CGFloat = 50, lineGap: CGFloat = 10 * sp, staffGap: CGFloat = 46 * sp
            let p = CGMutablePath()
            var y: CGFloat = 90
            while y + lineGap * 4 <= h - 50 {
                for i in 0..<5 {
                    p.move(to: CGPoint(x: m, y: y + CGFloat(i) * lineGap))
                    p.addLine(to: CGPoint(x: w - m, y: y + CGFloat(i) * lineGap))
                }
                y += lineGap * 4 + staffGap
            }
            add(p, color: paper.boldLineColor.withAlphaComponent(0.8), width: 0.9)
        case .ruled:
            ruled(spacing: 32 * sp, top: 120, bottom: 50)
            vertical(x: 96, from: 0, to: h, color: paper.marginColor, width: 1.2)
        case .narrowRuled:
            ruled(spacing: 24 * sp, top: 100, bottom: 40)
            vertical(x: 80, from: 0, to: h, color: paper.marginColor, width: 1.2)
        case .grid:
            let p = CGMutablePath()
            let step: CGFloat = 25 * sp
            var x: CGFloat = step
            while x < w { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h)); x += step }
            var y: CGFloat = step
            while y < h { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y)); y += step }
            add(p, color: paper.lineColor.withAlphaComponent(0.75), width: 0.7)
        case .dotted:
            let p = CGMutablePath()
            let step: CGFloat = 25 * sp
            let r: CGFloat = 1.5
            var y: CGFloat = step
            while y < h {
                var x: CGFloat = step
                while x < w {
                    p.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                    x += step
                }
                y += step
            }
            add(p, color: paper.lineColor, width: 0, filled: true)
        case .cornell:
            let header: CGFloat = 130
            let summary: CGFloat = h - 220
            ruled(spacing: 32 * sp, top: header + 32 * sp, bottom: 230, fromX: 220)
            horizontal(y: header, color: paper.lineColor, width: 1.6)
            horizontal(y: summary, color: paper.lineColor, width: 1.6)
            vertical(x: 220, from: header, to: summary, color: paper.lineColor, width: 1.6)
        }
        return result
    }

    /// The outline of a line of text, with its baseline at y = 0 (in UIKit's y-down space).
    static func textPath(_ text: String, size: CGFloat, bold: Bool) -> CGPath {
        let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
        let attr = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(attr)
        let out = CGMutablePath()
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return out }
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var points = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &points)
            for i in 0..<count {
                // Glyphs come y-up; flip them onto the page.
                var t = CGAffineTransform(translationX: points[i].x, y: 0).scaledBy(x: 1, y: -1)
                if let g = CTFontCreatePathForGlyph(font, glyphs[i], &t) { out.addPath(g) }
            }
        }
        return out
    }

    /// Draws the template into a Core Graphics context (used by PDF export).
    static func draw(template: PageTemplate, paper: PaperColor, in ctx: CGContext, size: CGSize = pageSize,
                     spacing: CGFloat = 1) {
        ctx.setFillColor(paper.uiColor.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        for layer in layers(template: template, paper: paper, size: size, spacing: spacing) {
            ctx.addPath(layer.path)
            if layer.filled {
                ctx.setFillColor(layer.color.cgColor)
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(layer.color.cgColor)
                ctx.setLineWidth(layer.lineWidth)
                ctx.strokePath()
            }
        }
    }
}
