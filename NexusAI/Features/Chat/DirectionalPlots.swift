import Foundation

extension AdaptiveMarkdown {
    // Older answers sometimes contain only the four directions below each missing image.
    static func directionalPlots(_ source: String) -> [Block] {
        let lines = source.components(separatedBy: "\n")
        var blocks = [Block]()
        var start = 0
        for (i, line) in lines.enumerated() where line.localizedCaseInsensitiveContains("график") {
            let axes = line.filter { $0.isLetter }.lowercased()
            let pv = axes.hasSuffix("pv")
            guard pv || axes.hasSuffix("vt") else { continue }
            let section = lines.dropFirst(i + 1).prefix(18).prefix { !$0.localizedCaseInsensitiveContains("график") }
            let arrows = section.filter { $0.contains("→") }.map { row in
                row.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "→" }
            }
            guard arrows.count == 4 else { continue }
            let states = ["1→2","2→3","3→4","4→1"]
            let allowed = pv
                ? [["вверх","вертикальнаялиниявверх"], ["вправоивнизпогиперболе","внизивправопогиперболе"], ["вниз","вертикальнаялиниявниз"], ["влево","горизонтальнаялиниявлево"]]
                : [["вправо","горизонтальнаялиниявправо"], ["вверх","вертикальнаялиниявверх"], ["влево","горизонтальнаялиниявлево"], ["внизподиагонали","внизивлево","наклоннаяпрямаявнизивлево"]]
            guard states.indices.allSatisfy({ j in
                allowed[j].contains(where: { arrows[j] == states[j] + $0 })
            }) else { continue }
            // Relative positions only. These diagrams have no numeric ticks or numeric readout.
            let points: [[Double]] = pv ? [[1,1],[1,6],[3,2],[3,1]] : [[1,1],[6,1],[6,3],[3,3]]
            let plot = ChatPlot(type: .cycle, title: pv ? "p(V)" : "V(T)", xLabel: pv ? "V" : "T",
                                yLabel: pv ? "p" : "V", points: points, labels: ["1","2","3","4"],
                                schematic: true, curvedCycle: pv)
            blocks.append(.markdown(lines[start...i].joined(separator: "\n")))
            blocks.append(.plot(plot))
            start = i + 1
        }
        if start < lines.count { blocks.append(.markdown(lines[start...].joined(separator: "\n"))) }
        return blocks
    }
}
