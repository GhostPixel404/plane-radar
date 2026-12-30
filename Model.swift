import CoreLocation

struct Plane: Identifiable {
    let id, callsign, type: String
    let isHelicopter, isMilitary: Bool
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

/// For the many helicopters that do not send their category.
/// shortcut: common types only, add the code of any helicopter that shows up as a plane.
private let helicopterTypes = Set("""
    A109 A119 A129 A139 A149 A169 A189 ALO2 ALO3 AS32 AS3B AS50 AS55 AS65 B06 B06T B105 B212 B222 B230 B407 B412 B427 B429 B430 B47G B505 \
    BK17 EC20 EC25 EC30 EC35 EC45 EC55 EC75 EH10 EN28 EN48 EXPL G2CA GAZL H160 H269 H46 H47 H500 H53 H53S H60 H64 HUCO KA27 KA32 KA50 KA52 \
    KMAX LAMA LYNX MI2 MI24 MI26 MI28 MI8 NH90 PUMA R22 R44 R66 S269 S330 S61 S64 S76 S92 TIGR UH1 UH1Y W3
    """.split(separator: " ").map(String.init))

/// Turns an adsb.fi reply into airborne planes, extending the trails of planes already known.
func decodePlanes(_ data: Data, now: Date, known: [Plane]) throws -> [Plane] {
    struct Reply: Decodable { let ac: [Aircraft] }
    struct Aircraft: Decodable {
        let hex: String
        let flight, r, t, category: String?
        let dbFlags: Int?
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
        guard let distance = ac.dst, let direction = ac.dir, ac.t != "TWR" else { return nil }  // control towers broadcast too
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
            type: ac.t ?? "----",
            isHelicopter: ac.category == "A7" || helicopterTypes.contains(ac.t ?? ""),
            isMilitary: (ac.dbFlags ?? 0) & 1 == 1, altitude: altitude,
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
