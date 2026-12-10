import Foundation

public struct MapPoint: Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(_ coordinate: Coordinate) {
        let latitude = min(max(coordinate.latitude, -85.051_128_78), 85.051_128_78) * .pi / 180
        x = (coordinate.longitude + 180) / 360
        y = (1 - log(tan(latitude) + 1 / cos(latitude)) / .pi) / 2
    }

    public var latitude: Double { atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi }

    public var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: x * 360 - 180) }

    public func distance(to other: MapPoint) -> Double {
        ((x - other.x) * (x - other.x) + (y - other.y) * (y - other.y)).squareRoot()
    }
}

public struct MapRect: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var center: MapPoint { MapPoint(x: x + width / 2, y: y + height / 2) }

    public static func fitting(_ points: [MapPoint], padding: Double, minimumMeters: Double) -> MapRect? {
        guard let first = points.first else { return nil }
        let minX = points.map(\.x).min() ?? first.x
        let maxX = points.map(\.x).max() ?? first.x
        let minY = points.map(\.y).min() ?? first.y
        let maxY = points.map(\.y).max() ?? first.y
        let middle = MapPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        let minimum = minimumMeters / (40_075_016.686 * cos(middle.latitude * .pi / 180))
        let width = max((maxX - minX) * (1 + 2 * padding), minimum)
        let height = max((maxY - minY) * (1 + 2 * padding), minimum)
        return MapRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height)
    }

    public func pointsPerUnit(width viewWidth: Double, height viewHeight: Double) -> Double {
        min(viewWidth / width, viewHeight / height)
    }
}

public enum LastStretch {
    public static let nearbyMeters = 80_000.0

    public static func frame(located: [Coordinate], home: Coordinate?) -> MapRect? {
        guard let current = located.last else {
            return home.flatMap { MapRect.fitting([MapPoint($0)], padding: 0, minimumMeters: 8_000) }
        }
        let anchor = home ?? current
        let previous = located.dropLast().last.flatMap { $0.meters(to: anchor) < nearbyMeters ? $0 : nil }
        let points = [previous, current, home].compactMap(\.self).map(MapPoint.init)
        return MapRect.fitting(points, padding: 0.3, minimumMeters: 3_000)
    }
}

public struct PinCluster<ID: Hashable & Sendable>: Hashable, Sendable {
    public var members: [ID]
    public var center: MapPoint
}

public enum PinClusters {
    public static func group<ID: Hashable & Sendable>(_ pins: [(id: ID, point: MapPoint)], minimumSeparation: Double) -> [PinCluster<ID>] {
        var clusters: [PinCluster<ID>] = []
        var points: [[MapPoint]] = []
        for pin in pins {
            let near = clusters.indices
                .map { (index: $0, distance: clusters[$0].center.distance(to: pin.point)) }
                .filter { $0.distance < minimumSeparation }
                .min { $0.distance < $1.distance }
            if let index = near?.index {
                clusters[index].members.append(pin.id)
                points[index].append(pin.point)
                let count = Double(points[index].count)
                clusters[index].center = MapPoint(x: points[index].map(\.x).reduce(0, +) / count, y: points[index].map(\.y).reduce(0, +) / count)
            } else {
                clusters.append(PinCluster(members: [pin.id], center: pin.point))
                points.append([pin.point])
            }
        }
        return clusters
    }
}

public enum MapCardSummary {
    public static func text(onMap: Int, unlocated: [String]) -> String {
        let shown = "\(onMap) on the map"
        switch unlocated.count {
        case 0: return shown
        case 1: return "\(shown) · no location yet: \(unlocated[0])"
        default: return "\(shown) · \(unlocated.count) have no location yet"
        }
    }
}
