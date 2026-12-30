import CoreLocation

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

/// Ignores small shifts and rough fixes, because every move restarts the trails.
func hasMoved(from old: CLLocation, to new: CLLocation) -> Bool {
    new.horizontalAccuracy >= 0 && new.distance(from: old) > max(2000, new.horizontalAccuracy)
}

/// Four decimals is about 11 m, as fine as a Mac can tell.
func coordinates(_ spot: CLLocationCoordinate2D) -> String {
    String(format: "%.4f° %@, %.4f° %@", abs(spot.latitude), spot.latitude < 0 ? "S" : "N", abs(spot.longitude), spot.longitude < 0 ? "W" : "E")
}

/// Decides which planes to announce: each one once, until it has been gone for half an hour.
struct NearbyWatch {
    static let radius = 10.0  // nautical miles
    private var lastSeen: [String: Date] = [:]

    mutating func arrivals(in planes: [Plane], at time: Date) -> [Plane] {
        lastSeen = lastSeen.filter { time.timeIntervalSince($0.value) < 30 * 60 }
        let near = planes.filter { hypot($0.x, $0.y) <= Self.radius }.sorted { hypot($0.x, $0.y) < hypot($1.x, $1.y) }
        let new = near.filter { lastSeen[$0.id] == nil }
        for plane in near { lastSeen[plane.id] = time }
        return new
    }
}

/// One message for everything that just arrived, so a busy sky does not flood you.
func announcement(for planes: [Plane]) -> (title: String, body: String)? {
    guard let plane = planes.first else { return nil }
    if planes.count > 1 { return ("\(planes.count) planes nearby", planes.map(\.callsign).joined(separator: ", ")) }
    let height = plane.altitude.map { "\(Int($0).formatted()) ft" } ?? "height unknown"
    return ("\(plane.callsign) is nearby", "\(plane.type), \(height), \(String(format: "%.1f", hypot(plane.x, plane.y) * 1.852)) km away")
}
