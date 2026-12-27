import Foundation
import Testing
@testable import TernCore

struct TabGroupTests {
    private let math = TabGroup(name: "Math", color: .blue), code = TabGroup(name: "Code", color: .green)

    @Test func tabsOfAGroupStayTogether() {
        var groups = TabGroups<String>(), order = ["a", "b", "c", "d", "e"]
        groups.insert(math, around: ["b", "e"], order: &order)
        #expect(order == ["a", "b", "e", "c", "d"])
        groups.add("a", to: math.id, order: &order)
        #expect(order == ["b", "e", "a", "c", "d"])
        #expect(groups.tabs(in: math.id, order: order) == ["b", "e", "a"])
        // Again changes nothing.
        groups.add("b", to: math.id, order: &order)
        #expect(order == ["b", "e", "a", "c", "d"])
    }

    @Test func aTabLeavesBehindItsGroup() {
        var groups = TabGroups<String>(), order = ["a", "b", "c", "d"]
        groups.insert(math, around: ["a", "b", "c"], order: &order)
        groups.remove("a", order: &order)
        #expect(order == ["b", "c", "a", "d"])
        #expect(groups.group(of: "a") == nil && groups.group(of: "b") == math)
    }

    @Test func aGroupFromTheMiddleOfAnotherDoesNotSplitIt() {
        var groups = TabGroups<String>(), order = ["a", "b", "c", "d"]
        groups.insert(math, around: ["a", "b", "c"], order: &order)
        groups.insert(code, around: ["b"], order: &order)
        #expect(order == ["a", "c", "b", "d"])
        #expect(groups.group(of: "b") == code)
        groups.add("c", to: code.id, order: &order)
        #expect(order == ["a", "b", "c", "d"])
    }

    @Test func aGroupEndsWithItsLastTab() {
        var groups = TabGroups<String>(), order = ["a", "b"]
        groups.insert(math, around: ["a"], order: &order)
        groups.insert(code, around: ["b"], order: &order)
        groups.add("a", to: code.id, order: &order)
        #expect(groups.all == [code])
        groups.forget("a")
        #expect(groups.all == [code])
        groups.forget("b")
        #expect(groups.all.isEmpty)
        // Nothing to put a group around.
        groups.insert(math, around: ["gone"], order: &order)
        #expect(groups.all.isEmpty)
    }

    @Test func aFoldedGroupShowsOnlyTheTabInFront() {
        var groups = TabGroups<String>(), order = ["a", "b", "c"]
        groups.insert(math, around: ["a", "b"], order: &order)
        #expect(groups.items(order: order, active: "c") == [.label(math, count: 2), .tab("a", math), .tab("b", math), .tab("c", nil)])
        groups.update(math.id) { $0.isCollapsed = true }
        let folded = groups.all[0]
        #expect(groups.items(order: order, active: "c") == [.label(folded, count: 2), .tab("c", nil)])
        #expect(groups.items(order: order, active: "b") == [.label(folded, count: 2), .tab("b", folded), .tab("c", nil)])
        groups.dissolve(math.id)
        #expect(groups.items(order: order, active: "c") == [.tab("a", nil), .tab("b", nil), .tab("c", nil)])
    }

    @Test func colorsAreSpread() {
        var groups = TabGroups<Int>(), order = Array(0..<7), colors: [TabGroup.Color] = []
        for tab in order {
            colors.append(groups.nextColor)
            groups.insert(TabGroup(name: "\(tab)", color: groups.nextColor), around: [tab], order: &order)
        }
        #expect(colors == TabGroup.Color.allCases + [.blue])
    }
}
