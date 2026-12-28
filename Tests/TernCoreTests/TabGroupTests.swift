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

    @Test func aTabJoinsOrLeavesByWhereItLands() {
        var groups = TabGroups<String>(), order = ["a", "b", "c", "d"]
        groups.insert(math, around: ["b", "c"], order: &order)
        groups.move("d", to: .beside("b", after: false), order: &order)
        #expect(order == ["a", "d", "b", "c"] && groups.group(of: "d") == math)
        groups.move("d", to: .beside("c", after: true), order: &order)
        #expect(order == ["a", "b", "c", "d"] && groups.group(of: "d") == math)
        groups.move("c", to: .around(math.id, after: false), order: &order)
        #expect(order == ["a", "c", "b", "d"] && groups.group(of: "c") == nil)
        groups.move("b", to: .beside("a", after: false), order: &order)
        #expect(order == ["b", "a", "c", "d"] && groups.group(of: "b") == nil)
        groups.move("a", to: .into(math.id), order: &order)
        #expect(order == ["b", "c", "d", "a"] && groups.group(of: "a") == math)
        groups.move("d", to: .end, order: &order)
        #expect(order == ["b", "c", "a", "d"] && groups.group(of: "d") == nil)
        // Its last tab, put beside its own group: the group ends.
        groups.move("a", to: .around(math.id, after: false), order: &order)
        #expect(order == ["b", "c", "a", "d"] && groups.all.isEmpty)
        groups.move("a", to: .beside("a", after: true), order: &order)
        #expect(order == ["b", "c", "a", "d"])
    }

    @Test func aGroupMovesAsAWhole() {
        var groups = TabGroups<String>(), order = ["a", "b", "c", "d", "e"]
        groups.insert(math, around: ["a", "b"], order: &order)
        groups.insert(code, around: ["d", "e"], order: &order)
        groups.move(group: math.id, to: .beside("c", after: true), order: &order)
        #expect(order == ["c", "a", "b", "d", "e"])
        // Never inside the other group.
        groups.move(group: math.id, to: .beside("d", after: true), order: &order)
        #expect(order == ["c", "d", "e", "a", "b"])
        groups.move(group: math.id, to: .around(code.id, after: false), order: &order)
        #expect(order == ["c", "a", "b", "d", "e"])
        groups.move(group: math.id, to: .beside("a", after: true), order: &order)
        #expect(order == ["c", "a", "b", "d", "e"])
        groups.move(group: math.id, to: .end, order: &order)
        #expect(order == ["c", "d", "e", "a", "b"] && groups.group(of: "a") == math)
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
