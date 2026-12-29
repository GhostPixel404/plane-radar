import Foundation

@main struct ModelCheck {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let json = Data("""
        {"ac":[
          {"hex":"a","flight":"UAE1  ","t":"A388","alt_baro":8000,"gs":360,"track":90,"dst":10,"dir":0,"seen_pos":0},
          {"hex":"b","alt_baro":"ground","dst":1,"dir":0},
          {"hex":"c","r":"A6-X","flight":"   ","alt_geom":500,"dst":2,"dir":90}, {"hex":"d"}]}
        """.utf8)

        let first = try decodePlanes(json, now: now, known: [])
        assert(first.map(\.callsign) == ["UAE1", "A6-X"])  // no ground traffic, no missing positions
        assert(first[1].altitude == 500)

        let later = first[0].position(at: now.addingTimeInterval(10))  // 360 kt east = 1 nm in 10 s
        assert(abs(later.x - 1) < 1e-9 && abs(later.y - 10) < 1e-9 && later.z == 8000)

        let second = try decodePlanes(json, now: now, known: first)
        assert(second[0].trail == [[first[0].x, first[0].y, 8000]])
        print("checks ok")
    }
}
