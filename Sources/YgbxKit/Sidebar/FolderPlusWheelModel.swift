import CoreGraphics
import Foundation
import SwiftUI

/// One agent that currently has at least one live task open in a folder.
/// Deduped by template id — `count` is how many open tasks of that agent the
/// folder holds.
struct FolderPlusWheelAgent: Equatable, Identifiable {
    let id: String
    let title: String
    let symbol: String
    let iconAsset: String?
    let tintHex: String?
    /// First token of the launch command (`claude`, `dsh-tui`) — the hub's
    /// second line while the slot is hovered.
    let command: String?
    /// Full launch command — the "More" list's second line.
    let launchCommand: String?
    var count: Int
}

enum FolderPlusWheelSlotKind: Equatable {
    case terminal
    case agent
    case more
}

/// One slot on the ring. The order of `slots` is the clockwise order starting
/// at 12 o'clock, so `slots[0]` is always Terminal and — whenever the folder
/// has more than four open agents — `slots[1]` is "More" (top-right).
struct FolderPlusWheelSlot: Equatable, Identifiable {
    let kind: FolderPlusWheelSlotKind
    let agent: FolderPlusWheelAgent
    /// Only filled for `.more`: the agents that did not fit on the ring.
    let overflow: [FolderPlusWheelAgent]

    var id: String { kind == .more ? "more" : agent.id }
    var isMore: Bool { kind == .more }
}

/// Pure rules + geometry for the folder `+` wheel. View-free so the slot
/// contract (max five slots, "More" pinned top-right, hit zones by nearest
/// angle) is testable without a window.
enum FolderPlusWheelRules {
    /// Terminal + agents (+ "More") never exceed five slots.
    static let maxSlots = 5
    /// How many agents fit on the ring before "More" takes a slot.
    static let directAgentLimit = maxSlots - 1   // 4
    /// Agents still shown on the ring once "More" is present.
    static let visibleAgentsWithMore = maxSlots - 2   // 3

    // Geometry in points, view coordinates (y-down), matching the prototype.
    static let baseRadius: CGFloat = 148
    static let ringRadius: CGFloat = 88
    static let badgeRadius: CGFloat = 29
    static let hubRadius: CGFloat = 42
    static let hitInnerRadius: CGFloat = 46
    static let hitOuterRadius: CGFloat = 154
    static let popDistance: CGFloat = 8
    static let containerMargin: CGFloat = 8
    static let morePanelWidth: CGFloat = 236
    static let morePanelGap: CGFloat = 10
    static let moreRowHeight: CGFloat = 44
    static let moreChromeHeight: CGFloat = 68
    static let morePanelMaxHeight: CGFloat = 460

    /// Degrees an icon covers on the ring, plus a hair of clearance — the
    /// connecting arc between two neighbours stops just outside both badges.
    static var linkGapDegrees: Double {
        asin(min(1, badgeRadius / ringRadius)) * 180 / .pi + 3.5
    }

    // MARK: Slots

    static func terminalAgent(shellName: String, terminalCount: Int) -> FolderPlusWheelAgent {
        FolderPlusWheelAgent(
            id: AgentTemplate.terminal.id,
            title: AgentTemplate.terminal.title,
            symbol: AgentTemplate.terminal.symbol,
            iconAsset: nil,
            tintHex: nil,
            command: shellName,
            launchCommand: shellName,
            count: terminalCount
        )
    }

    static func moreAgent(title: String, count: Int) -> FolderPlusWheelAgent {
        FolderPlusWheelAgent(
            id: "more",
            title: title,
            symbol: "ellipsis",
            iconAsset: nil,
            tintHex: nil,
            command: nil,
            launchCommand: nil,
            count: count
        )
    }

    /// `agents` is already deduped in open order (see `agentItems(from:)`).
    ///
    ///  • 0–4 agents: Terminal + every agent, straight around the ring.
    ///  • 5+ agents: `[Terminal, More, first three agents]` — "More" is always
    ///    the second slot, i.e. the top-right one (~2 o'clock), and every
    ///    remaining agent lives in the secondary list.
    static func slots(
        terminal: FolderPlusWheelAgent,
        agents: [FolderPlusWheelAgent],
        moreTitle: String
    ) -> [FolderPlusWheelSlot] {
        let terminalSlot = FolderPlusWheelSlot(kind: .terminal, agent: terminal, overflow: [])
        let agentSlots = agents.map { FolderPlusWheelSlot(kind: .agent, agent: $0, overflow: []) }
        if agentSlots.count <= directAgentLimit {
            return [terminalSlot] + agentSlots
        }
        let shown = Array(agentSlots.prefix(visibleAgentsWithMore))
        let overflow = Array(agents.dropFirst(visibleAgentsWithMore))
        let more = FolderPlusWheelSlot(
            kind: .more,
            agent: moreAgent(title: moreTitle, count: overflow.count),
            overflow: overflow
        )
        return [terminalSlot, more] + shown
    }

    /// Collapse the folder's open task templates (in display order) into the
    /// terminal count plus per-agent deduped items. Terminal tasks never
    /// appear as agents; every other template shows up once, in the order its
    /// first task appears.
    static func agentItems(from templates: [AgentTemplate]) -> (terminalCount: Int, agents: [FolderPlusWheelAgent]) {
        let terminalID = AgentTemplate.terminal.id
        var terminalCount = 0
        var order: [String] = []
        var byID: [String: FolderPlusWheelAgent] = [:]
        for template in templates {
            if template.id == terminalID {
                terminalCount += 1
                continue
            }
            if byID[template.id] != nil {
                byID[template.id]?.count += 1
                continue
            }
            order.append(template.id)
            let launch = template.initialCommand
            let command = launch?.split(separator: " ").first.map(String.init)
            byID[template.id] = FolderPlusWheelAgent(
                id: template.id,
                title: template.title,
                symbol: template.symbol,
                iconAsset: template.iconAsset,
                tintHex: template.tintHex,
                command: command,
                launchCommand: launch,
                count: 1
            )
        }
        return (terminalCount, order.compactMap { byID[$0] })
    }

    // MARK: Geometry

    /// Slot angles in degrees: slot 0 at 12 o'clock (-90°), the rest clockwise.
    static func angles(count: Int) -> [Double] {
        guard count > 0 else { return [] }
        let step = 360.0 / Double(count)
        return (0..<count).map { -90 + Double($0) * step }
    }

    static func stepDegrees(count: Int) -> Double {
        count > 0 ? 360 / Double(count) : 360
    }

    /// Offset of a slot's centre from the disc centre. The active slot pops
    /// outward along its own angle.
    static func ringOffset(index: Int, count: Int, active: Bool) -> CGSize {
        let all = angles(count: count)
        guard index >= 0, index < all.count else { return .zero }
        let rad = all[index] * .pi / 180
        let distance = ringRadius + (active ? popDistance : 0)
        return CGSize(width: cos(rad) * distance, height: sin(rad) * distance)
    }

    /// The disc stays fully inside the container even when the anchor (the `+`
    /// button) sits near a window edge.
    static func discCenter(anchor: CGPoint, container: CGSize) -> CGPoint {
        let margin = baseRadius + containerMargin
        let maxX = max(margin, container.width - margin)
        let maxY = max(margin, container.height - margin)
        return CGPoint(
            x: min(max(anchor.x, margin), maxX),
            y: min(max(anchor.y, margin), maxY)
        )
    }

    /// Which slot sits under `point`: nearest slot angle wins, as long as the
    /// pointer is in the ring band outside the hub and inside the disc's
    /// outer margin. Nil inside the hub, beyond the rim, or outside.
    static func hitIndex(at point: CGPoint, center: CGPoint, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let dx = point.x - center.x
        let dy = point.y - center.y
        let distance = hypot(dx, dy)
        guard distance >= hitInnerRadius, distance <= hitOuterRadius else { return nil }
        let degrees = atan2(dy, dx) * 180 / .pi
        let all = angles(count: count)
        var best = 0
        var bestDelta = Double.greatestFiniteMagnitude
        for (index, angle) in all.enumerated() {
            var delta = (degrees - angle).truncatingRemainder(dividingBy: 360)
            if delta > 180 { delta -= 360 } else if delta < -180 { delta += 360 }
            let magnitude = abs(delta)
            if magnitude < bestDelta {
                bestDelta = magnitude
                best = index
            }
        }
        return bestDelta <= stepDegrees(count: count) / 2 ? best : nil
    }

    /// Whether a slot wears the little count bubble on its icon. Only the
    /// "More" slot does — it says how many agents are waiting in the list.
    /// Terminal and agents never show counts; the ring is icons only.
    static func showsCount(for slot: FolderPlusWheelSlot) -> Bool {
        slot.kind == .more
    }

    static func morePanelHeight(rowCount: Int) -> CGFloat {
        min(CGFloat(Int(moreChromeHeight) + rowCount * Int(moreRowHeight)), morePanelMaxHeight)
    }

    /// The secondary list opens to the right of the disc like a flyout,
    /// vertically centred on the disc, clamped to the container.
    static func morePanelOrigin(center: CGPoint, rowCount: Int, container: CGSize) -> CGPoint {
        let height = morePanelHeight(rowCount: rowCount)
        let preferredX = center.x + baseRadius + morePanelGap
        let maxX = max(containerMargin, container.width - morePanelWidth - containerMargin)
        let maxY = max(containerMargin, container.height - height - containerMargin)
        return CGPoint(
            x: min(max(preferredX, containerMargin), maxX),
            y: min(max(center.y - height / 2, containerMargin), maxY)
        )
    }
}
