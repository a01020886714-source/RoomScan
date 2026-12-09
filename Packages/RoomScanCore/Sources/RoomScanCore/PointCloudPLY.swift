import Foundation

/// 바이너리 리틀엔디언 PLY. CloudCompare·MeshLab에서 열 수 있고 앱에서 다시 읽는다.
/// 정점 16바이트: float x, y, z · uchar red, green, blue, label
nonisolated public enum PointCloudPLY {
    public enum Error: Swift.Error, Equatable {
        case missingHeader
        case unsupportedFormat(String)
        case truncated(expected: Int, actual: Int)
    }

    static let properties = [
        "property float x", "property float y", "property float z",
        "property uchar red", "property uchar green", "property uchar blue",
        "property uchar label",
    ]
    static let vertexSize = 16

    public static func encode(_ points: [ScanPoint]) -> Data {
        var header = "ply\nformat binary_little_endian 1.0\ncomment RoomScan colored point cloud (meters, ARSession world)\n"
        header += "element vertex \(points.count)\n"
        header += properties.joined(separator: "\n") + "\nend_header\n"
        var data = Data(header.utf8)
        let headerCount = data.count
        data.count = headerCount + points.count * vertexSize
        data.withUnsafeMutableBytes { raw in
            let base = raw.baseAddress!.advanced(by: headerCount)
            for (i, p) in points.enumerated() {
                let o = base.advanced(by: i * vertexSize)
                o.storeBytes(of: p.position.x.bitPattern.littleEndian, toByteOffset: 0, as: UInt32.self)
                o.storeBytes(of: p.position.y.bitPattern.littleEndian, toByteOffset: 4, as: UInt32.self)
                o.storeBytes(of: p.position.z.bitPattern.littleEndian, toByteOffset: 8, as: UInt32.self)
                o.storeBytes(of: p.color.x, toByteOffset: 12, as: UInt8.self)
                o.storeBytes(of: p.color.y, toByteOffset: 13, as: UInt8.self)
                o.storeBytes(of: p.color.z, toByteOffset: 14, as: UInt8.self)
                o.storeBytes(of: p.label.rawValue, toByteOffset: 15, as: UInt8.self)
            }
        }
        return data
    }

    public static func decode(_ data: Data) throws -> [ScanPoint] {
        let marker = Data("end_header\n".utf8)
        guard let range = data.range(of: marker),
              let header = String(data: data[data.startIndex..<range.lowerBound], encoding: .utf8)
        else { throw Error.missingHeader }

        let lines = header.split(separator: "\n").map(String.init)
        guard lines.first == "ply" else { throw Error.missingHeader }
        guard lines.contains("format binary_little_endian 1.0") else {
            throw Error.unsupportedFormat("binary_little_endian 1.0 only")
        }
        guard let vertexLine = lines.first(where: { $0.hasPrefix("element vertex ") }),
              let count = Int(vertexLine.dropFirst("element vertex ".count)), count >= 0
        else { throw Error.unsupportedFormat("missing vertex count") }
        let props = lines.filter { $0.hasPrefix("property ") }
        guard props == properties else { throw Error.unsupportedFormat(props.joined(separator: ",")) }

        let bodyStart = range.upperBound
        let expected = count * vertexSize
        let actual = data.endIndex - bodyStart
        guard actual >= expected else { throw Error.truncated(expected: expected, actual: actual) }

        var points: [ScanPoint] = []
        points.reserveCapacity(count)
        data[bodyStart..<(bodyStart + expected)].withUnsafeBytes { raw in
            for i in 0..<count {
                let o = i * vertexSize
                func f(_ off: Int) -> Float {
                    Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o + off, as: UInt32.self)))
                }
                points.append(ScanPoint(
                    position: SIMD3(f(0), f(4), f(8)),
                    color: SIMD3(raw[o + 12], raw[o + 13], raw[o + 14]),
                    label: PointLabel(rawValue: raw[o + 15]) ?? .unknown))
            }
        }
        return points
    }
}
