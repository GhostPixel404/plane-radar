import Foundation

struct Plane: Identifiable {
    let id, callsign, type: String
    let altitude: Double?  // feet
    let speed, track, climb: Double  // knots, degrees, feet per minute
    let x, y: Double  // nautical miles east and north of you, at fixTime
    let fixTime: Date
    var trail: [SIMD3<Double>] = []  // earlier x, y, altitude

    /// Fixes arrive every 5 s, so glide along the last known course in between.
    func position(at time: Date) -> SIMD3<Double> {
        let flown = speed * time.timeIntervalSince(fixTime) / 3600
        let course = track * .pi / 180
        return [x + flown * sin(course), y + flown * cos(course), altitude ?? 0]
    }
}

/// Turns an adsb.fi reply into airborne planes, extending the trails of planes already known.
func decodePlanes(_ data: Data, now: Date, known: [Plane]) throws -> [Plane] {
    struct Reply: Decodable { let ac: [Aircraft] }
    struct Aircraft: Decodable {
        let hex: String
        let flight, r, t: String?
        let alt_baro: Altitude?
        let alt_geom, gs, track, baro_rate, dst, dir, seen_pos: Double?
    }
    enum Altitude: Decodable {
        case ground, feet(Double)
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            self = (try? value.decode(Double.self)).map(Altitude.feet) ?? .ground
        }
    }

    let trails = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return try JSONDecoder().decode(Reply.self, from: data).ac.compactMap { ac in
        guard let distance = ac.dst, let direction = ac.dir else { return nil }
        var altitude = ac.alt_geom
        switch ac.alt_baro {
        case .ground: return nil
        case .feet(let feet): altitude = feet
        case nil: break
        }
        let bearing = direction * .pi / 180
        let callsign = ac.flight?.trimmingCharacters(in: .whitespaces) ?? ""
        var plane = Plane(
            id: ac.hex, callsign: callsign.isEmpty ? ac.r ?? ac.hex.uppercased() : callsign,
            type: ac.t ?? "----", altitude: altitude,
            speed: ac.gs ?? 0, track: ac.track ?? 0, climb: ac.baro_rate ?? 0,
            x: distance * sin(bearing), y: distance * cos(bearing),
            fixTime: now.addingTimeInterval(-(ac.seen_pos ?? 0)))
        if let old = trails[ac.hex] {
            plane.trail = (old.trail + [[old.x, old.y, old.altitude ?? 0]]).suffix(36)
        }
        return plane
    }
}
