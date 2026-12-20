import Foundation

/// Android v1.0.39 `FaceLayout`: action letters in physical order South, East, West, North
/// (the positions a pad reports as A, B, X, Y). Letters name functions, not printed labels:
/// A confirm, B cancel, X unit list, Y map. Virtual and physical pads keep separate orders.
public enum FaceLayout {
    public static let xbox = "ABXY"
    public static let nintendo = "BAYX"
    public static let actions = ["A 확인", "B 취소", "X 유닛", "Y 지도"]
    public static let positionNames = ["아래", "오른쪽", "왼쪽", "위"]

    public static func valid(_ order: String?, xbox legacyXbox: Bool) -> String {
        if let order = order, order.count == 4,
           order.contains("A"), order.contains("B"), order.contains("X"), order.contains("Y") {
            return order
        }
        return legacyXbox ? xbox : nintendo
    }

    /// Put `action` at `position`, swapping with whichever position held it (never duplicates).
    public static func swap(_ order: String, position: Int, action: Character) -> String {
        var map = Array(order)
        guard map.count == 4, (0..<4).contains(position), let from = map.firstIndex(of: action) else { return order }
        map[from] = map[position]
        map[position] = action
        return String(map)
    }

    public static func name(_ order: String) -> String {
        order == nintendo ? "닌텐도" : order == xbox ? "Xbox" : "사용자 지정"
    }

    public static func summary(virtual: String, physical: String) -> String {
        virtual == physical ? name(virtual) : "개별 지정"
    }

    /// Function letter shown at a physical position (0 below, 1 right, 2 left, 3 above).
    public static func action(at position: Int, in order: String) -> Character {
        let map = Array(valid(order, xbox: false))
        return (0..<4).contains(position) ? map[position] : "A"
    }
}
