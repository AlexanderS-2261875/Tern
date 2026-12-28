import Foundation

/// A named, colored set of tabs that sit side by side and fold away together.
public struct TabGroup: Codable, Sendable, Equatable, Identifiable {
    public enum Color: String, Codable, Sendable, CaseIterable { case blue, green, amber, purple, teal, red }

    public var id = UUID()
    public var name: String
    public var color: Color
    public var isCollapsed = false

    public init(name: String, color: Color) { (self.name, self.color) = (name, color) }
}

/// Which tabs belong to which group. The order of the tabs is kept by whoever owns them; every change here
/// adjusts it so that the tabs of a group stay together.
public struct TabGroups<Tab: Hashable & Sendable>: Sendable, Equatable {
    public enum Item: Sendable, Equatable {
        /// The label in front of a group, with how many tabs it has.
        case label(TabGroup, count: Int)
        case tab(Tab, TabGroup?)
    }

    /// A place in the row to move something to.
    public enum Spot: Sendable, Equatable {
        /// Next to a tab, and in the same group as that tab.
        case beside(Tab, after: Bool)
        /// Next to a whole group, outside it.
        case around(TabGroup.ID, after: Bool)
        /// Behind the last tab of a group, in it.
        case into(TabGroup.ID)
        /// Behind everything, in no group.
        case end
    }

    public private(set) var all: [TabGroup] = []
    private var membership: [Tab: TabGroup.ID] = [:]

    public init() {}

    public func group(of tab: Tab) -> TabGroup? { membership[tab].flatMap { id in all.first { $0.id == id } } }

    public func tabs(in id: TabGroup.ID, order: [Tab]) -> [Tab] { order.filter { membership[$0] == id } }

    /// A color no group has yet, or else the one used least.
    public var nextColor: TabGroup.Color {
        let used = Dictionary(grouping: all, by: \.color).mapValues(\.count)
        // The first of equals, so that colors come in a fixed order.
        return TabGroup.Color.allCases.reduce(.blue) { used[$1, default: 0] < used[$0, default: 0] ? $1 : $0 }
    }

    /// Puts a new group around these tabs, where the first of them is.
    public mutating func insert(_ group: TabGroup, around tabs: [Tab], order: inout [Tab]) {
        guard let first = tabs.first(where: order.contains), !all.contains(where: { $0.id == group.id }) else { return }
        remove(first, order: &order)
        all.append(group)
        membership[first] = group.id
        for tab in tabs { add(tab, to: group.id, order: &order) }
    }

    /// Moves a tab to the end of a group.
    public mutating func add(_ tab: Tab, to id: TabGroup.ID, order: inout [Tab]) {
        guard membership[tab] != id, all.contains(where: { $0.id == id }), let index = order.firstIndex(of: tab) else { return }
        forget(tab)
        order.remove(at: index)
        let end = order.lastIndex { membership[$0] == id }.map { $0 + 1 } ?? min(index, order.count)
        order.insert(tab, at: end)
        membership[tab] = id
    }

    /// Moves a tab, which joins or leaves a group by where it lands.
    public mutating func move(_ tab: Tab, to spot: Spot, order: inout [Tab]) {
        guard let index = order.firstIndex(of: tab) else { return }
        var rest = order
        rest.remove(at: index)
        let target: (index: Int, group: TabGroup.ID?)
        switch spot {
        case .beside(let other, let after):
            guard let place = rest.firstIndex(of: other) else { return }
            target = (after ? place + 1 : place, membership[other])
        case .around(let id, let after):
            // Alone in this group, it stays where it is and only the group goes.
            target = (edge(of: id, after: after, in: rest) ?? index, nil)
        case .into(let id): return add(tab, to: id, order: &order)
        case .end: target = (rest.count, nil)
        }
        rest.insert(tab, at: target.index)
        order = rest
        guard membership[tab] != target.group else { return }
        forget(tab)
        membership[tab] = target.group
    }

    /// Moves a group with all its tabs. It never ends up inside another one.
    public mutating func move(group id: TabGroup.ID, to spot: Spot, order: inout [Tab]) {
        let block = tabs(in: id, order: order), rest = order.filter { membership[$0] != id }
        let index: Int?
        switch spot {
        case .beside(let other, let after):
            if let group = membership[other] { index = edge(of: group, after: after, in: rest) } else { index = rest.firstIndex(of: other).map { after ? $0 + 1 : $0 } }
        case .around(let other, let after): index = edge(of: other, after: after, in: rest)
        case .into(let other): index = edge(of: other, after: true, in: rest)
        case .end: index = rest.count
        }
        if let index { order = rest[..<index] + block + rest[index...] }
    }

    private func edge(of id: TabGroup.ID, after: Bool, in order: [Tab]) -> Int? {
        after ? order.lastIndex { membership[$0] == id }.map { $0 + 1 } : order.firstIndex { membership[$0] == id }
    }

    /// Takes a tab out of its group and puts it right behind it.
    public mutating func remove(_ tab: Tab, order: inout [Tab]) {
        guard let id = membership[tab], let index = order.firstIndex(of: tab), let last = order.lastIndex(where: { membership[$0] == id }) else { return }
        order.remove(at: index)
        order.insert(tab, at: last)
        forget(tab)
    }

    /// For a tab that is gone. A group ends with its last tab.
    public mutating func forget(_ tab: Tab) {
        guard let id = membership.removeValue(forKey: tab), !membership.values.contains(id) else { return }
        all.removeAll { $0.id == id }
    }

    /// Lets go of the tabs of a group, which stay where they are.
    public mutating func dissolve(_ id: TabGroup.ID) {
        membership = membership.filter { $0.value != id }
        all.removeAll { $0.id == id }
    }

    public mutating func update(_ id: TabGroup.ID, _ change: (inout TabGroup) -> Void) {
        if let index = all.firstIndex(where: { $0.id == id }) { change(&all[index]) }
    }

    /// What the row of tabs shows. A folded group still shows the tab in front, so it is always clear where you are.
    public func items(order: [Tab], active: Tab?) -> [Item] {
        var result: [Item] = [], labelled: Set<TabGroup.ID> = []
        for tab in order {
            let group = group(of: tab)
            if let group, labelled.insert(group.id).inserted { result.append(.label(group, count: tabs(in: group.id, order: order).count)) }
            if group?.isCollapsed != true || tab == active { result.append(.tab(tab, group)) }
        }
        return result
    }
}
