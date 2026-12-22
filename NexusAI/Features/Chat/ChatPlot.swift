import SwiftUI

struct ChatPlot: Decodable, Equatable {
    enum Kind: String, Decodable { case line, area, scatter, bar, pie, cycle }
    let type: Kind
    let title, xLabel, yLabel: String?
    let points: [[Double]]
    let labels: [String]?
    let schematic: Bool?
    private(set) var sourceSketch: String? = nil
    private(set) var curvedCycle: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case type, title, xLabel, yLabel, points, labels, schematic, curvedCycle
    }

    static func guidance(_ input: String) -> String {
        guard ["график", "шрафик", "диаграм", "построй", "начерт", "chart", "plot", "graph", "gráfic", "diagram"].contains(where: { input.localizedCaseInsensitiveContains($0) }) else { return "" }
        return """
        Return every requested graph in its own fenced `chart` JSON block for the app to render locally as a PNG. Use {"type":"line","title":"…","xLabel":"…","yLabel":"…","points":[[0,1],[1,2]],"labels":["A","B"]}. Types: line, area, scatter, bar, pie, cycle. For measured graphs use data from the problem only. For qualitative graphs use schematic:true with relative, unscaled positions. For a four-state p(V) cycle with a hyperbola from state 2 to 3 set curvedCycle:true. Never substitute ASCII art for the chart, invent axes or values, or return a chart as a remote image link.
        """
    }

    static func decode(_ source: String, language: String) -> ChatPlot? {
        guard source.utf8.count <= 65536 else { return nil }
        if language == "text" || language.isEmpty { return sketch(source) }
        let data = Data(source.utf8)
        let decoder = JSONDecoder()
        guard let plot = (try? decoder.decode(Self.self, from: data)) ?? (try? decoder.decode(CategoryChart.self, from: data))?.plot,
              (1...512).contains(plot.points.count),
              plot.points.allSatisfy({ $0.count == 2 && $0.allSatisfy { abs($0) <= 1e100 } }),
              plot.labels == nil || plot.labels?.count == plot.points.count,
              (plot.labels ?? []).allSatisfy({ $0.count <= 100 }),
              plot.curvedCycle != true || (plot.type == .cycle && plot.points.count == 4) else { return nil }
        if plot.type == .pie {
            guard plot.points.count <= 24, plot.points.allSatisfy({ $0[1] >= 0 }), plot.points.contains(where: { $0[1] > 0 }) else { return nil }
        }
        if plot.type == .cycle && plot.points.count < 3 { return nil }
        return plot
    }

    // A single categorical series can also arrive as a Chart.js config.
    private struct CategoryChart: Decodable {
        struct Series: Decodable { let label: String?; let data: [Double] }
        struct Payload: Decodable { let labels: [String]; let datasets: [Series] }
        let type: Kind
        let data: Payload
        var plot: ChatPlot? {
            guard type == .bar || type == .pie, data.datasets.count == 1, let series = data.datasets.first else { return nil }
            let pairs = series.data.enumerated().map { [Double($0.offset), $0.element] }
            return ChatPlot(type: type, title: series.label, xLabel: nil, yLabel: nil,
                            points: pairs, labels: data.labels, schematic: false)
        }
    }

    // Only infer relative positions from an unambiguous clockwise four-state sketch.
    private static func sketch(_ text: String) -> ChatPlot? {
        let rows = text.components(separatedBy: "\n")
        let content = rows.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard rows.count <= 80, let vertical = content.first, let horizontal = content.last,
              ((vertical == "p" && horizontal.contains("V")) || (vertical == "V" && horizontal.contains("T"))),
              text.contains("↑"), text.contains("←"), text.contains("↓") else { return nil }
        var coords = [[Double]]()
        for digit in "1234" {
            let matches = rows.enumerated().compactMap { row, value -> (Int, Int)? in
                let chars = Array(value)
                let xs = chars.indices.filter { chars[$0] == digit }
                return xs.count == 1 ? (row, xs[0]) : nil
            }
            guard matches.count == 1, let match = matches.first else { return nil }
            coords.append([Double(match.1), -Double(match.0)])
        }
        let curved = text.contains("↘") || text.contains("╲") || text.localizedCaseInsensitiveContains("гипербол")
        let pressureVolume = vertical == "p"
        let validPressureVolume = coords[0][0] < coords[3][0] &&
            abs(coords[0][1] - coords[3][1]) <= 1 && abs(coords[0][0] - coords[1][0]) <= 2 &&
            abs(coords[2][0] - coords[3][0]) <= 2 && coords[1][1] > coords[2][1] && coords[2][1] > coords[3][1]
        let validVolumeTemperature = coords[0][0] < coords[1][0] && coords[3][0] < coords[2][0] &&
            abs(coords[0][1] - coords[1][1]) <= 1 && abs(coords[2][1] - coords[3][1]) <= 1 &&
            coords[2][1] > coords[1][1] && coords[3][1] > coords[0][1]
        guard pressureVolume ? validPressureVolume : validVolumeTemperature else { return nil }
        var plot = Self(type: .cycle, title: pressureVolume ? "p–V" : "V–T",
                        xLabel: pressureVolume ? "V" : "T", yLabel: vertical,
                        points: coords, labels: ["1", "2", "3", "4"], schematic: true)
        plot.sourceSketch = text
        plot.curvedCycle = pressureVolume && curved
        return plot
    }
}

struct ChatPlotView: View {
    let plot: ChatPlot
    var exporting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var selection: Int?
    @State private var appeared = false
    private var ink: Color { scheme == .dark ? .cyan : .blue }
    private var category: Bool { plot.type == .bar || plot.type == .pie }
    private func hue(_ i: Int) -> Color {
        Color(hue: (Double(i) * 0.618 + 0.54).truncatingRemainder(dividingBy: 1), saturation: 0.72, brightness: scheme == .dark ? 0.98 : 0.72)
    }
    private func number(_ n: Double) -> String { String(format: "%.4g", n) }
    private func label(_ i: Int) -> String { plot.labels?[i] ?? number(plot.points[i][0]) }
    private func detail(_ i: Int) -> String {
        let p = plot.points[i]
        if plot.schematic == true { return plot.labels?[i] ?? String(i + 1) }
        if category { return "\(label(i)) · \(p[1].formatted(.number.precision(.significantDigits(1...15))))" }
        return [plot.labels?[i], "\(plot.xLabel ?? "x") = \(p[0])", "\(plot.yLabel ?? "y") = \(p[1])"].compactMap { $0 }.joined(separator: "   ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let title = plot.title { Text(title).font(.headline) }
                Spacer(minLength: 0)
                if !exporting { SharePlotButton(plot: plot) }
            }
            if plot.type != .pie, let y = plot.yLabel { Text(y).font(.caption).foregroundStyle(.secondary) }
            GeometryReader { geo in
                let layout = Layout(plot, geo.size)
                Canvas { context, _ in draw(&context, layout) }
                    .contentShape(Rectangle())
                    .onTapGesture { location in selection = layout.hit(location) }
                    .accessibilityHidden(true)
                    .overlay(alignment: .top) {
                        if let selection, plot.points.indices.contains(selection) {
                            Text(detail(selection)).font(.caption.bold()).padding(7)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                                .allowsHitTesting(false)
                        }
                    }
            }
            .frame(height: 206)
            if plot.type != .pie, let x = plot.xLabel { Text(x).font(.caption).frame(maxWidth: .infinity, alignment: .trailing) }
            if !exporting, let source = plot.sourceSketch {
                DisclosureGroup("Original sketch") {
                    Text(source).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }.font(.subheadline)
            } else if plot.type == .pie {
                ForEach(plot.points.indices, id: \.self) { i in
                    if exporting { pieLegend(i) } else { entry(i) }
                }
            } else if !exporting {
                DisclosureGroup("Data") {
                    LazyVStack { ForEach(plot.points.indices, id: \.self) { i in entry(i) } }
                }.font(.subheadline)
            }
        }
        .padding(12)
        .clipped()
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.11)))
        .opacity(exporting || appeared || reduceMotion ? 1 : 0.45)
        .onAppear {
            if exporting || reduceMotion { appeared = true }
            else { withAnimation(.easeOut(duration: 0.26)) { appeared = true } }
        }
        .onChange(of: plot) { _ in selection = nil }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatPlot")
    }

    private func pieLegend(_ i: Int) -> some View {
        HStack {
            Circle().fill(hue(i)).frame(width: 10, height: 10)
            Text(detail(i)).font(.subheadline.monospacedDigit())
        }.frame(minHeight: 44)
    }

    private func entry(_ i: Int) -> some View {
        Button { selection = selection == i ? nil : i } label: {
            HStack {
                if plot.type == .pie { Circle().fill(hue(i)).frame(width: 10, height: 10) }
                Text(detail(i)).font(.subheadline.monospacedDigit())
                Spacer()
                if selection == i { Image(systemName: "checkmark") }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private struct Layout {
        let box: CGRect
        let positions: [CGPoint]
        let fractions: [Double]
        let low, high, left, right: Double
        var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }
        var radius: CGFloat { min(box.width, box.height) / 2 }
        func y(_ v: Double) -> CGFloat { box.maxY - (v - low) / (high - low) * box.height }
        init(_ plot: ChatPlot, _ size: CGSize) {
            let pie = plot.type == .pie
            let bar = plot.type == .bar
            let inset: CGFloat = pie ? 0 : plot.schematic == true ? 26 : 58
            let rect = CGRect(x: inset, y: 22, width: max(1, size.width - inset - (pie ? 0 : 26)), height: size.height - 48)
            box = rect
            let xs = plot.points.map { $0[0] }
            let ys = plot.points.map { $0[1] }
            let relative = plot.schematic == true && plot.sourceSketch == nil
            let zero = bar || plot.type == .area || relative
            let a = relative ? min(0, xs.min()!) : xs.min()!, b = xs.max()!
            let c = zero ? min(0, ys.min()!) : ys.min()!
            let d = zero ? max(0, ys.max()!) : ys.max()!
            let dx = a == b ? max(1, abs(a) * 0.1) : 0
            let dy = c == d ? max(1, abs(c) * 0.1) : 0
            left = a - dx; right = b + dx; low = c - dy; high = d + dy
            var ends = [Double]()
            if pie {
                let total = ys.reduce(0,+)
                var sum = 0.0
                for value in ys { sum += value; ends.append(sum / total) }
            }
            fractions = ends
            var pts = [CGPoint]()
            for i in xs.indices {
                let fx = bar ? (Double(i) + 0.5) / Double(xs.count) : (xs[i] - left) / (right - left)
                let fy = (ys[i] - low) / (high - low)
                pts.append(CGPoint(x: rect.minX + fx * rect.width, y: rect.maxY - fy * rect.height))
            }
            positions = pts
        }
        func hit(_ p: CGPoint) -> Int? {
            if !fractions.isEmpty {
                let x = p.x - center.x, y = p.y - center.y
                guard hypot(x,y) <= radius else { return nil }
                let f = atan2(y,x) / (2 * .pi)
                return fractions.firstIndex { $0 >= (f < 0 ? f + 1 : f) }
            }
            func distance(_ q: CGPoint) -> CGFloat { hypot(q.x - p.x, q.y - p.y) }
            return positions.indices.min { distance(positions[$0]) < distance(positions[$1]) }
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ l: Layout) {
        let r = l.box, pts = l.positions
        func segment(_ a: CGPoint, _ b: CGPoint) -> Path {
            var path = Path(); path.move(to: a); path.addLine(to: b); return path
        }
        if plot.type == .pie {
            var start = 0.0
            for (i,end) in l.fractions.enumerated() {
                var path = Path()
                path.move(to: l.center)
                path.addArc(center: l.center, radius: l.radius, startAngle: .degrees(start * 360), endAngle: .degrees(end * 360), clockwise: false)
                path.closeSubpath()
                ctx.fill(path, with: .color(hue(i)))
                ctx.stroke(path, with: .color(.primary.opacity(0.3)))
                if end - start > 0.1 {
                    let angle = CGFloat((start + end) * Double.pi)
                    let pos = CGPoint(x: l.center.x + cos(angle)*l.radius*0.63, y: l.center.y + sin(angle)*l.radius*0.63)
                    let badge = CGRect(x: pos.x-18, y: pos.y-10, width: 36, height: 20)
                    ctx.fill(Path(roundedRect: badge, cornerRadius: 10), with: .color(.black.opacity(0.66)))
                    ctx.draw(Text("\(Int(((end-start)*100).rounded()))%").font(.caption.bold()).foregroundColor(.white), at: pos)
                }
                start = end
            }
            return
        }
        let sketch = plot.schematic == true
        for i in 0...4 {
            let t = Double(i)/4
            let y = r.maxY - r.height*t
            ctx.stroke(segment(CGPoint(x:r.minX,y:y), CGPoint(x:r.maxX,y:y)), with: .color(.primary.opacity(0.13)))
            if !sketch {
                ctx.draw(Text(number(l.low+(l.high-l.low)*t)).font(.caption2), at: CGPoint(x:r.minX-5,y:y), anchor: .trailing)
                if plot.type != .bar && i.isMultiple(of: 2) {
                    ctx.draw(Text(number(l.left+(l.right-l.left)*t)).font(.caption2), at: CGPoint(x:r.minX+r.width*t,y:r.maxY+15))
                }
            }
        }
        let margin: CGFloat = plot.sourceSketch == nil ? 0 : 15
        let origin = CGPoint(x:r.minX - margin, y:r.maxY + margin)
        ctx.stroke(segment(origin, CGPoint(x:origin.x,y:r.minY-8)), with:.color(.secondary))
        ctx.stroke(segment(origin, CGPoint(x:r.maxX+8,y:origin.y)), with:.color(.secondary))
        if sketch && plot.sourceSketch?.contains("0") == true {
            ctx.draw(Text("0").font(.caption2), at: CGPoint(x: origin.x - 3, y: origin.y + 13), anchor: .trailing)
        }
        if plot.type == .bar {
            let w = r.width / CGFloat(pts.count)
            for (i,p) in pts.enumerated() {
                let rect = CGRect(x:p.x-w*0.35,y:min(p.y,l.y(0)),width:w*0.7,height:abs(p.y-l.y(0)))
                ctx.fill(Path(roundedRect:rect,cornerRadius:3), with:.color(ink.opacity(selection == i ? 1 : 0.8)))
                if i.isMultiple(of:max(1,Int(ceil(52/w)))) {
                    ctx.draw(Text(String(label(i).prefix(6))).font(.caption2),at:CGPoint(x:p.x,y:r.maxY+15))
                }
            }
            return
        }
        // Interpolate in 1/V so an isotherm follows pV = constant through both supplied states.
        func isotherm(_ t: CGFloat) -> CGPoint {
            let a = pts[1], b = pts[2]
            let v1 = plot.points[1][0], v2 = plot.points[2][0]
            let ratio: CGFloat = plot.sourceSketch == nil && v1 > 0 && v2 > 0 ? CGFloat(v2/v1) : 3
            let fraction = t / (t + (1-t) / max(0.0001, ratio))
            return CGPoint(x: a.x + (b.x-a.x)*t, y: a.y + (b.y-a.y)*fraction)
        }
        if plot.type != .scatter {
            var line = Path()
            if plot.curvedCycle == true {
                line.move(to: pts[0])
                line.addLine(to: pts[1])
                for step in 1...64 { line.addLine(to: isotherm(CGFloat(step) / 64)) }
                line.addLine(to: pts[3])
            } else { line.addLines(pts) }
            if plot.type == .cycle { line.closeSubpath() }
            if plot.type == .area {
                var fill = line
                fill.addLine(to:CGPoint(x:pts.last!.x,y:l.y(0)))
                fill.addLine(to:CGPoint(x:pts[0].x,y:l.y(0)))
                fill.closeSubpath()
                ctx.fill(fill,with:.color(ink.opacity(0.18)))
            }
            ctx.stroke(line,with:.color(ink),style:StrokeStyle(lineWidth:2.5,lineJoin:.round))
        }
        for (i,p) in pts.enumerated() {
            if plot.type == .cycle {
                let q = pts[(i+1)%pts.count]
                var angle = atan2(q.y-p.y,q.x-p.x)
                var mid = CGPoint(x:(q.x+p.x)/2,y:(q.y+p.y)/2)
                if i == 1, plot.curvedCycle == true {
                    mid = isotherm(0.5)
                    let before = isotherm(0.49), after = isotherm(0.51)
                    angle = atan2(after.y-before.y, after.x-before.x)
                }
                for delta in [CGFloat(-0.5), CGFloat(0.5)] {
                    let tip = CGPoint(x:mid.x-9*cos(angle+delta),y:mid.y-9*sin(angle+delta))
                    ctx.stroke(segment(mid,tip),with:.color(ink),lineWidth:2)
                }
                if pts.count <= 8 {
                    let tag = plot.labels?[i] ?? String(i+1)
                    let x = p.x + (p.x < r.midX ? 13 : -13)
                    let y = p.y - 13
                    ctx.draw(Text(String(tag.prefix(5))).font(.caption.bold()), at: CGPoint(x:x, y:y))
                }
            }
            if pts.count < 40 || plot.type == .scatter || selection == i {
                let radius: CGFloat = selection == i ? 7 : 3.5
                ctx.fill(Path(ellipseIn:CGRect(x:p.x-radius,y:p.y-radius,width:radius*2,height:radius*2)),with:.color(ink))
            }
        }
    }
}
