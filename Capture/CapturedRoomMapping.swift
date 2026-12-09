import Foundation
import RoomPlan

extension StructurePrimitive {
    /// RoomPlan CapturedRoom → 프레임워크 독립 구조 목록
    static func primitives(from room: CapturedRoom) -> [StructurePrimitive] {
        func surface(_ s: CapturedRoom.Surface, _ kind: StructureKind) -> StructurePrimitive {
            let category: String = switch s.category {
            case .wall: "wall"
            case .opening: "opening"
            case .window: "window"
            case .door(let isOpen): isOpen ? "door(open)" : "door"
            case .floor: "floor"
            @unknown default: "surface"
            }
            return StructurePrimitive(id: s.identifier, kind: kind, category: category,
                                      confidence: "\(s.confidence)", transform: s.transform,
                                      dimensions: s.dimensions)
        }
        var out: [StructurePrimitive] = []
        out += room.walls.map { surface($0, .wall) }
        out += room.doors.map { surface($0, .door) }
        out += room.windows.map { surface($0, .window) }
        out += room.openings.map { surface($0, .opening) }
        out += room.floors.map { surface($0, .floor) }
        out += room.objects.map { o in
            StructurePrimitive(id: o.identifier, kind: .object, category: "\(o.category)",
                               confidence: "\(o.confidence)", transform: o.transform, dimensions: o.dimensions)
        }
        return out
    }
}
