import Foundation

/// Finds a place for every node: linked ones near each other, the others apart, and no two on top of each other.
public enum RDFLayout {
    public struct Link: Sendable {
        public var from: Int
        public var to: Int
        /// How much room its text needs.
        public var label: CGSize
        /// Leads to something more general, which belongs above.
        public var rises: Bool

        public init(from: Int, to: Int, label: CGSize, rises: Bool = false) {
            (self.from, self.to, self.label, self.rises) = (from, to, label, rises)
        }
    }

    /// Up to this many nodes, a part of the graph is put in straight rows and columns. That takes too long for more.
    private static let straight = 120

    /// `known` are the places of nodes that were there before. They stay, so that the picture does not jump while the file is edited.
    public static func places(sizes: [CGSize], edges: [Link], known: [Int: CGPoint] = [:]) -> [CGPoint] {
        guard known.isEmpty else { return added(sizes, edges, known) }
        // Each part that hangs together gets a picture of its own, and then they are put side by side.
        var places = [CGPoint](repeating: .zero, count: sizes.count)
        var parts: [(nodes: [Int], places: [CGPoint], box: CGRect)] = []
        for (nodes, links) in split(sizes.count, edges) {
            let own = nodes.map { sizes[$0] }
            let found = nodes.count <= straight ? RDFGrid.places(own, links) : settle(own, links, start: nodes.indices.map(spiral))
            var box = zip(own, found).reduce(CGRect.null) { $0.union(frame($1.0, $1.1)) }
            for link in links where found[link.from].x == found[link.to].x {
                // What is written beside a line down can stick out.
                box = box.union(CGRect(x: found[link.from].x, y: found[link.from].y, width: link.label.width + 10, height: 1))
            }
            parts.append((nodes, found, box.insetBy(dx: -30, dy: -30)))
        }
        // The biggest first, in rows about as wide as all of it is high.
        parts.sort { ($0.box.height, $1.nodes[0]) > ($1.box.height, $0.nodes[0]) }
        let width = max(parts.map(\.box.width).max() ?? 0, parts.reduce(0) { $0 + $1.box.width * $1.box.height }.squareRoot() * 1.1)
        var x = 0.0, y = 0.0, row = 0.0
        for part in parts {
            if x > 0, x + part.box.width > width { (x, y, row) = (0, y + row, 0) }
            for (node, place) in zip(part.nodes, part.places) { places[node] = CGPoint(x: place.x - part.box.minX + x, y: place.y - part.box.minY + y) }
            x += part.box.width
            row = max(row, part.box.height)
        }
        return places
    }

    private static func frame(_ size: CGSize, _ place: CGPoint) -> CGRect {
        CGRect(x: place.x - size.width / 2, y: place.y - size.height / 2, width: size.width, height: size.height)
    }

    private static func spiral(_ i: Int) -> CGPoint {
        let angle = Double(i) * 2.399963, radius = 90 * Double(i + 1).squareRoot()
        return CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }

    /// The parts of a graph that are not linked to each other, with their links renumbered.
    private static func split(_ count: Int, _ edges: [Link]) -> [(nodes: [Int], links: [Link])] {
        var root = Array(0..<count)
        func find(_ i: Int) -> Int {
            var i = i
            while root[i] != i {
                root[i] = root[root[i]]
                i = root[i]
            }
            return i
        }
        for edge in edges {
            let a = find(edge.from), b = find(edge.to)
            root[max(a, b)] = min(a, b)
        }
        var part: [Int: Int] = [:], parts: [(nodes: [Int], links: [Link])] = [], index = [Int](repeating: 0, count: count)
        for i in 0..<count {
            let top = find(i)
            if part[top] == nil {
                part[top] = parts.count
                parts.append(([], []))
            }
            index[i] = parts[part[top]!].nodes.count
            parts[part[top]!].nodes.append(i)
        }
        for edge in edges { parts[part[find(edge.from)]!].links.append(Link(from: index[edge.from], to: index[edge.to], label: edge.label, rises: edge.rises)) }
        return parts
    }

    /// Puts new nodes in the best free spot straight beside what they are linked to, or else below everything.
    private static func added(_ sizes: [CGSize], _ edges: [Link], _ known: [Int: CGPoint]) -> [CGPoint] {
        var links = [[Link]](repeating: [], count: sizes.count)
        for edge in edges where edge.from != edge.to {
            links[edge.from].append(edge)
            links[edge.to].append(edge)
        }
        var places = [CGPoint?](repeating: nil, count: sizes.count)
        for (i, place) in known where i < sizes.count { places[i] = place }
        var waiting = sizes.indices.filter { places[$0] == nil }
        while !waiting.isEmpty {
            // First those that are linked to something with a place.
            let next = waiting.firstIndex { links[$0].contains { places[$0.from] != nil || places[$0.to] != nil } }
            let node = waiting.remove(at: next ?? 0), size = sizes[node]
            let link = links[node].first { places[$0.from] != nil || places[$0.to] != nil }
            let frames = sizes.indices.compactMap { i in places[i].map { frame(sizes[i], $0) } }
            guard let link, let near = places[link.from == node ? link.to : link.from] else {
                let all = frames.reduce(CGRect.null) { $0.union($1) }
                places[node] = all.isNull ? .zero : CGPoint(x: all.minX + size.width / 2, y: all.maxY + 60 + size.height / 2)
                continue
            }
            let other = sizes[link.from == node ? link.to : link.from]
            let across = (size.width + other.width) / 2 + link.label.width + 44, down = (size.height + other.height) / 2 + link.label.height + 40
            var best: (cost: Double, place: CGPoint)?
            for y in -8...8 {
                for x in -2...2 where x != 0 || y != 0 {
                    let place = CGPoint(x: near.x + Double(x) * across, y: near.y + Double(y) * down), box = frame(size, place).insetBy(dx: -14, dy: -14)
                    guard !frames.contains(where: { $0.intersects(box) }) else { continue }
                    var cost = Double(abs(x)) + Double(abs(y)) * 1.2 + (x != 0 && y != 0 ? 1.2 : 0)
                    let isAbove = y < 0
                    cost += link.rises ? (isAbove == (link.to == node) && y != 0 ? 0 : 3) : (isAbove ? 0.3 : 0) + (x < 0 ? 0.1 : 0)
                    for frame in frames where !frame.contains(near) && hits(frame, near, place) { cost += 4 }
                    // Nor on a line that is there already.
                    for edge in edges { if let from = places[edge.from], let to = places[edge.to], hits(box, from, to) { cost += 4 } }
                    if best == nil || cost < best!.cost { best = (cost, place) }
                }
            }
            places[node] = best?.place ?? CGPoint(x: near.x + across, y: near.y)
        }
        var x = places.map { Double($0!.x) }, y = places.map { Double($0!.y) }
        separate(&x, &y, sizes)
        return sizes.indices.map { CGPoint(x: x[$0], y: y[$0]) }
    }

    /// Whether a straight line runs through a box.
    public static func hits(_ box: CGRect, _ a: CGPoint, _ b: CGPoint) -> Bool {
        var first = 0.0, last = 1.0
        for (start, step, low, high) in [(a.x, b.x - a.x, box.minX, box.maxX), (a.y, b.y - a.y, box.minY, box.maxY)] {
            if step == 0 {
                if start <= low || start >= high { return false }
            } else {
                let enter = (low - start) / step, leave = (high - start) / step
                (first, last) = (max(first, min(enter, leave)), min(last, max(enter, leave)))
            }
        }
        return first < last
    }

    /// Lets linked nodes pull and all nodes push until they come to rest.
    private static func settle(_ sizes: [CGSize], _ edges: [Link], start: [CGPoint]) -> [CGPoint] {
        let count = sizes.count
        var x = start.map { Double($0.x) }, y = start.map { Double($0.y) }
        let rounds = count > 200 ? 200 : 400
        let lengths = edges.map { $0.label.width + (sizes[$0.from].width + sizes[$0.to].width) / 2 + 40 }
        let push = 110.0 * 110
        var moveX = x, moveY = y
        for round in 0..<rounds {
            for i in 0..<count { (moveX[i], moveY[i]) = (-x[i] * 0.02, -y[i] * 0.03) }
            for i in 0..<count {
                for j in (i + 1)..<max(count, i + 1) {
                    var dx = x[i] - x[j], dy = y[i] - y[j]
                    if dx == 0, dy == 0 { (dx, dy) = (0.1 * Double(i + 1), 0.1) }
                    let force = push / (dx * dx + dy * dy)
                    moveX[i] += dx * force
                    moveY[i] += dy * force
                    moveX[j] -= dx * force
                    moveY[j] -= dy * force
                }
            }
            for (edge, length) in zip(edges, lengths) where edge.from != edge.to {
                let dx = x[edge.from] - x[edge.to], dy = y[edge.from] - y[edge.to]
                let square = dx * dx + dy * dy, distance = max(1, square.squareRoot())
                // Text runs sideways, so a link needs its full length only in that direction. Shorter than that it hardly pulls.
                let rest = (length * abs(dx) + 100 * abs(dy)) / distance
                let force = distance > rest ? distance / length : push * distance / (rest * rest * rest)
                moveX[edge.from] -= dx * force
                moveY[edge.from] -= dy * force
                moveX[edge.to] += dx * force
                moveY[edge.to] += dy * force
                // A node on somebody else's link would hide what is written on it.
                guard square > 1, round > rounds / 3 else { continue }
                for i in 0..<count where i != edge.from && i != edge.to {
                    let along = ((x[i] - x[edge.to]) * dx + (y[i] - y[edge.to]) * dy) / square
                    guard along > 0.05, along < 0.95 else { continue }
                    let awayX = x[i] - x[edge.to] - dx * along, awayY = y[i] - y[edge.to] - dy * along
                    let distance = max(1, (awayX * awayX + awayY * awayY).squareRoot())
                    guard distance < 50 else { continue }
                    let strength = (50 - distance) * 6 / distance
                    moveX[i] += awayX * strength
                    moveY[i] += awayY * strength
                }
            }
            let limit = 90 * (1 - Double(round) / Double(rounds)) + 0.5
            for i in 0..<count {
                let length = (moveX[i] * moveX[i] + moveY[i] * moveY[i]).squareRoot()
                guard length > 0 else { continue }
                let step = min(length, limit) / length
                x[i] += moveX[i] * step
                y[i] += moveY[i] * step
            }
        }
        separate(&x, &y, sizes)
        return (0..<count).map { CGPoint(x: x[$0], y: y[$0]) }
    }

    /// Pushes boxes that overlap apart, along the side that needs the least.
    private static func separate(_ x: inout [Double], _ y: inout [Double], _ sizes: [CGSize]) {
        let count = sizes.count
        for _ in 0..<120 {
            var moved = false
            for i in 0..<count {
                for j in (i + 1)..<max(count, i + 1) {
                    let dx = x[j] - x[i], dy = y[j] - y[i]
                    let overX = (sizes[i].width + sizes[j].width) / 2 + 16 - abs(dx)
                    let overY = (sizes[i].height + sizes[j].height) / 2 + 16 - abs(dy)
                    guard overX > 0.01, overY > 0.01 else { continue }
                    moved = true
                    if overX < overY {
                        let half = overX / 2 * (dx < 0 ? -1 : 1)
                        x[i] -= half
                        x[j] += half
                    } else {
                        let half = overY / 2 * (dy < 0 ? -1 : 1)
                        y[i] -= half
                        y[j] += half
                    }
                }
            }
            if !moved { return }
        }
    }
}

/// Puts the nodes of one connected part on the crossings of a grid, so that most arrows run straight across or straight down.
/// It searches for short arrows that do not cross each other or run through a node.
private struct RDFGrid {
    private struct Cell: Equatable {
        var x = 0, y = 0
    }

    private static let side = 128
    private let edges: [(from: Int, to: Int, rises: Bool)]
    private let incident: [[Int]]
    private let neighbors: [[Int]]
    private var cells: [Cell]
    /// Which node is on a cell, or -1.
    private var taken = [Int](repeating: -1, count: side * side)
    private var isMoving: [Bool]
    private var random: UInt64 = 0x9E3779B97F4A7C15

    private init(_ count: Int, _ links: [RDFLayout.Link]) {
        // Links between the same two nodes run beside each other, so they count once.
        var seen: Set<[Int]> = []
        edges = links.filter { $0.from != $0.to && seen.insert([min($0.from, $0.to), max($0.from, $0.to)]).inserted }.map { ($0.from, $0.to, $0.rises) }
        var incident = [[Int]](repeating: [], count: count), neighbors = incident
        for (i, edge) in edges.enumerated() {
            incident[edge.from].append(i)
            incident[edge.to].append(i)
            neighbors[edge.from].append(edge.to)
            neighbors[edge.to].append(edge.from)
        }
        (self.incident, self.neighbors) = (incident, neighbors)
        cells = [Cell](repeating: Cell(), count: count)
        isMoving = [Bool](repeating: false, count: count)
    }

    static func places(_ sizes: [CGSize], _ links: [RDFLayout.Link]) -> [CGPoint] {
        var grid = RDFGrid(sizes.count, links)
        grid.start()
        // One search can get stuck in a picture with a needless crossing, so the best of several is taken.
        let first = grid.cells
        var best: (cost: Double, cells: [Cell])?
        for _ in 0..<(sizes.count < 3 ? 1 : sizes.count <= 40 ? 8 : 3) {
            grid.put(Array(first.indices), first)
            grid.search()
            let cost = grid.cost(Array(first.indices))
            if best == nil || cost < best!.cost - 1e-9 { best = (cost, grid.cells) }
        }
        grid.cells = best!.cells
        return grid.points(sizes, links)
    }

    // MARK: Cost

    private static func between(_ value: Int, _ a: Int, _ b: Int) -> Bool { value > min(a, b) && value < max(a, b) }

    /// Whether an arrow runs through a node on this cell.
    private func blocks(_ cell: Cell, _ a: Cell, _ b: Cell) -> Bool {
        if a.x == b.x { return cell.x == a.x && Self.between(cell.y, a.y, b.y) }
        if a.y == b.y { return cell.y == a.y && Self.between(cell.x, a.x, b.x) }
        // To the next column an arrow can go from side to side, past everything.
        guard Self.between(cell.x, a.x, b.x) else { return false }
        let slope = Double(b.y - a.y) / Double(b.x - a.x)
        return abs(Double(a.y - cell.y) + slope * Double(cell.x - a.x)) < 0.25 + 0.35 * abs(slope)
    }

    private func cross(_ i: Int, _ j: Int) -> Bool {
        let a = edges[i], b = edges[j]
        if a.from == b.from || a.from == b.to || a.to == b.from || a.to == b.to { return false }
        let p = cells[a.from], q = cells[a.to], r = cells[b.from], s = cells[b.to]
        func turn(_ a: Cell, _ b: Cell, _ c: Cell) -> Int { ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)).signum() }
        return turn(p, q, r) * turn(p, q, s) < 0 && turn(r, s, p) * turn(r, s, q) < 0
    }

    private func length(_ i: Int) -> Double {
        let a = cells[edges[i].from], b = cells[edges[i].to]
        let x = abs(a.x - b.x), y = abs(a.y - b.y)
        var cost = Double(x) + Double(y) * 1.2
        if x > 0, y > 0 { cost += 1.2 }
        // What is more general stands above. Everything else rather reads to the right and down.
        if edges[i].rises { cost += b.y < a.y ? 0 : 3 } else { cost += (b.y < a.y ? 0.3 : 0) + (b.x < a.x ? 0.1 : 0) }
        return cost
    }

    /// Everything about the picture that depends on where these nodes are.
    private mutating func cost(_ nodes: [Int]) -> Double {
        var moving: [Int] = []
        for node in nodes { isMoving[node] = true }
        for node in nodes { for edge in incident[node] where !(isMoving[edges[edge].from] && isMoving[edges[edge].to] && edges[edge].to == node) { moving.append(edge) } }
        var cost = 0.0
        for i in moving {
            cost += length(i)
            let edge = edges[i]
            for node in cells.indices where node != edge.from && node != edge.to && blocks(cells[node], cells[edge.from], cells[edge.to]) { cost += 6 }
        }
        for (i, edge) in edges.enumerated() {
            let isMoved = isMoving[edge.from] || isMoving[edge.to]
            if !isMoved { for node in nodes where blocks(cells[node], cells[edge.from], cells[edge.to]) { cost += 6 } }
            for j in moving where (!isMoved || i > j) && cross(i, j) { cost += 4 }
        }
        for node in nodes { isMoving[node] = false }
        return cost
    }

    // MARK: Moves

    private func holder(_ cell: Cell) -> Int { taken[cell.y * Self.side + cell.x] }
    private static func isInside(_ cell: Cell) -> Bool { (0..<side).contains(cell.x) && (0..<side).contains(cell.y) }

    /// Moves nodes that are all on the grid to other cells, which must be free once they are gone.
    private mutating func put(_ nodes: [Int], _ to: [Cell]) {
        for node in nodes { taken[cells[node].y * Self.side + cells[node].x] = -1 }
        for (node, cell) in zip(nodes, to) {
            cells[node] = cell
            taken[cell.y * Self.side + cell.x] = node
        }
    }

    private mutating func next(_ limit: Int) -> Int {
        random ^= random << 13
        random ^= random >> 7
        random ^= random << 17
        return Int(random % UInt64(limit))
    }

    private static let near: [Cell] = [(1, 0), (0, 1), (-1, 0), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1), (2, 0), (0, 2), (-2, 0), (0, -2),
                                       (1, 2), (-1, 2), (1, -2), (-1, -2), (2, 1), (2, -1), (-2, 1), (-2, -1), (1, 3), (-1, 3), (1, -3), (-1, -3)].map(Cell.init)

    /// Every node beside the one that leads to it, from the best linked one outwards.
    private mutating func start() {
        let first = neighbors.indices.max { (neighbors[$0].count, $1) < (neighbors[$1].count, $0) } ?? 0
        var isPlaced = [Bool](repeating: false, count: cells.count), queue = [first], position = 0
        isPlaced[first] = true
        cells[first] = Cell(x: Self.side / 2, y: Self.side / 2)
        taken[cells[first].y * Self.side + cells[first].x] = first
        while position < queue.count {
            let node = queue[position]
            position += 1
            for other in neighbors[node] where !isPlaced[other] {
                isPlaced[other] = true
                queue.append(other)
                let home = cells[node], around = Self.near.map { Cell(x: home.x + $0.x, y: home.y + $0.y) }
                let free = around.first { Self.isInside($0) && holder($0) < 0 } ?? nearestFree(cells[node])
                cells[other] = free
                taken[free.y * Self.side + free.x] = other
            }
        }
    }

    private func nearestFree(_ cell: Cell) -> Cell {
        for ring in 1..<Self.side {
            for y in -ring...ring {
                for x in stride(from: -ring, through: ring, by: abs(y) == ring ? 1 : 2 * ring) {
                    let other = Cell(x: cell.x + x, y: cell.y + y)
                    if Self.isInside(other), holder(other) < 0 { return other }
                }
            }
        }
        return cell
    }

    /// Tries a node on a cell, trading places with the node that is there, and keeps what is not worse by more than `slack`.
    private mutating func move(_ node: Int, _ cell: Cell, slack: Double) -> Double {
        guard Self.isInside(cell), cells[node] != cell else { return 0 }
        let other = holder(cell), old = cells[node]
        let nodes = other < 0 ? [node] : [node, other], home = other < 0 ? [old] : [old, cell]
        let before = cost(nodes)
        put(nodes, other < 0 ? [cell] : [cell, old])
        let change = cost(nodes) - before
        if change < slack { return change }
        put(nodes, home)
        return 0
    }

    /// Tries a node on a free cell together with everything that hangs on it alone.
    private mutating func moveBranch(_ node: Int, _ x: Int, _ y: Int, slack: Double) -> Double {
        let nodes = [node] + neighbors[node].filter { neighbors[$0].count == 1 }, old = nodes.map { cells[$0] }
        let new = old.map { Cell(x: $0.x + x, y: $0.y + y) }
        guard new.allSatisfy({ Self.isInside($0) && (holder($0) < 0 || nodes.contains(holder($0))) }) else { return 0 }
        let before = cost(nodes)
        put(nodes, new)
        let change = cost(nodes) - before
        if change < slack { return change }
        put(nodes, old)
        return 0
    }

    private mutating func search() {
        guard cells.count > 1 else { return }
        let rounds = min(24_000, 2_000 + 500 * cells.count)
        var total = 0.0, best = 0.0, picture = cells
        for round in 0..<rounds {
            let heat = 2.5 * pow(0.02, Double(round) / Double(rounds))
            // The worse a change is, the smaller the chance that it stays.
            let slack = -log(Double(next(1_000_000) + 1) / 1_000_001) * heat
            let node = next(cells.count)
            if next(5) == 0 {
                let step = Self.near[next(8)]
                total += moveBranch(node, step.x, step.y, slack: slack)
            } else {
                let beside = cells[neighbors[node][next(neighbors[node].count)]], step = Self.near[next(Self.near.count)]
                total += move(node, Cell(x: beside.x + step.x, y: beside.y + step.y), slack: slack)
            }
            if total < best - 1e-9 { (best, picture) = (total, cells) }
        }
        put(Array(cells.indices), picture)
        // Last, only what makes it better.
        for _ in 0..<6 {
            var isBetter = false
            for node in cells.indices {
                for other in neighbors[node] {
                    for step in Self.near where move(node, Cell(x: cells[other].x + step.x, y: cells[other].y + step.y), slack: -1e-9) < 0 { isBetter = true }
                }
                for step in Self.near.prefix(8) where moveBranch(node, step.x, step.y, slack: -1e-9) < 0 { isBetter = true }
            }
            if !isBetter { break }
        }
    }

    // MARK: Points

    /// Columns as wide as what stands in them, with room between them for what is written on the arrows.
    private func points(_ sizes: [CGSize], _ links: [RDFLayout.Link]) -> [CGPoint] {
        let columns = Set(cells.map(\.x)).sorted(), rows = Set(cells.map(\.y)).sorted()
        let column = Dictionary(uniqueKeysWithValues: zip(columns, columns.indices)), row = Dictionary(uniqueKeysWithValues: zip(rows, rows.indices))
        var widths = [Double](repeating: 0, count: columns.count), heights = [Double](repeating: 0, count: rows.count)
        for (cell, size) in zip(cells, sizes) {
            widths[column[cell.x]!] = max(widths[column[cell.x]!], size.width)
            heights[row[cell.y]!] = max(heights[row[cell.y]!], size.height)
        }
        var gaps = [Double](repeating: 44, count: columns.count), drops = [Double](repeating: 52, count: rows.count)
        for link in links where link.from != link.to {
            let a = column[cells[link.from].x]!, b = column[cells[link.to].x]!, c = row[cells[link.from].y]!, d = row[cells[link.to].y]!
            if abs(a - b) == 1 {
                // The boxes themselves may leave room already.
                let inside = (widths[a] - sizes[link.from].width + widths[b] - sizes[link.to].width) / 2
                gaps[min(a, b)] = max(gaps[min(a, b)], link.label.width + 44 - (c == d ? inside : 0))
            } else if a == b, abs(c - d) == 1 {
                drops[min(c, d)] = max(drops[min(c, d)], link.label.height + 40)
                // Beside a line down there must be room too.
                if a < columns.count - 1 { gaps[a] = max(gaps[a], link.label.width + 24 - widths[a] / 2) }
            }
        }
        var x = [Double](), y = [Double](), at = 0.0
        for i in columns.indices {
            x.append(at + widths[i] / 2)
            at += widths[i] + gaps[i]
        }
        at = 0
        for i in rows.indices {
            y.append(at + heights[i] / 2)
            at += heights[i] + drops[i]
        }
        return cells.map { CGPoint(x: x[column[$0.x]!], y: y[row[$0.y]!]) }
    }
}
