import SwiftUI

struct FloorTotal: Equatable {
    let floor: String?
    let label: String
    let rooms: Int
    let areaM2: Double
}

enum FloorTotals {
    static func totals<Room: RoomSummarySource>(for rooms: [Room]) -> [FloorTotal] {
        var order: [String] = []
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        var areas: [String: Double] = [:]
        for room in rooms {
            let name = (room.floor ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.lowercased()
            if names[key] == nil {
                names[key] = name
                order.append(key)
            }
            counts[key, default: 0] += 1
            areas[key, default: 0] += room.floorAreaM2
        }
        let sorted = order.enumerated().sorted { lhs, rhs in
            let left = names[lhs.element] ?? ""
            let right = names[rhs.element] ?? ""
            if left.isEmpty != right.isEmpty { return right.isEmpty }
            let leftRank = HomeAggregator.floorRank(left)
            let rightRank = HomeAggregator.floorRank(right)
            if !left.isEmpty, leftRank != rightRank { return leftRank > rightRank }
            return lhs.offset < rhs.offset
        }
        return sorted.map { entry in
            let name = names[entry.element] ?? ""
            return FloorTotal(
                floor: name.isEmpty ? nil : name,
                label: name.isEmpty ? vuuroLocalized("Floor not set") : name,
                rooms: counts[entry.element] ?? 0,
                areaM2: areas[entry.element] ?? 0
            )
        }
    }

    static func line(_ total: FloorTotal) -> String {
        String(format: "%@ \u{00B7} %ld room%@ \u{00B7} %.1f m\u{00B2}", total.label, total.rooms, total.rooms == 1 ? "" : "s", total.areaM2)
    }

    static func propertyLine(_ totals: [FloorTotal]) -> String {
        String(format: "Property \u{00B7} %.1f m\u{00B2}", totals.reduce(0.0) { $0 + $1.areaM2 })
    }
}

struct FloorTotalsList<Room: RoomSummarySource>: View {
    let rooms: [Room]
    let identifierPrefix: String

    var body: some View {
        let totals = FloorTotals.totals(for: rooms)
        if !totals.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(totals.enumerated()), id: \.offset) { index, total in
                    Text(FloorTotals.line(total))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(VuuroColor.textPrimary)
                        .accessibilityIdentifier("\(identifierPrefix).floorTotal.\(index)")
                }
                if totals.count > 1 {
                    Text(FloorTotals.propertyLine(totals))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(VuuroColor.textPrimary)
                        .accessibilityIdentifier("\(identifierPrefix).propertyTotal")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum HeadroomSummary {
    static func areaM2(rooms: [FloorPlan.Room]) -> Double? {
        guard rooms.contains(where: { $0.headroomAreaM2 != nil }) else { return nil }
        return rooms.reduce(0.0) { $0 + ($1.headroomAreaM2 ?? $1.floorAreaM2) }
    }

    static func text(rooms: [FloorPlan.Room]) -> String? {
        areaM2(rooms: rooms).map { String(format: "%.1f m\u{00B2} with 1.5 m headroom", $0) }
    }
}
