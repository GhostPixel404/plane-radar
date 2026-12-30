import CoreLocation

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

        let kinds = try decodePlanes(Data(#"{"ac":[{"hex":"1","t":"A388","category":"A5","dbFlags":8},{"hex":"2","category":"A7"},{"hex":"3","t":"UH1","dbFlags":1},{"hex":"4","t":"C17","dbFlags":9},{"hex":"5","t":"TWR","dbFlags":1}]}"#
            .replacingOccurrences(of: "{\"hex\"", with: "{\"dst\":1,\"dir\":0,\"hex\"").utf8), now: now, known: [])
        assert(kinds.map(\.isHelicopter) == [false, true, true, false])
        assert(kinds.map(\.isMilitary) == [false, false, true, true])  // only the lowest flag means military

        let later = first[0].position(at: now.addingTimeInterval(10))  // 360 kt east = 1 nm in 10 s
        assert(abs(later.x - 1) < 1e-9 && abs(later.y - 10) < 1e-9 && later.z == 8000)

        let second = try decodePlanes(json, now: now, known: first)
        assert(second[0].trail == [[first[0].x, first[0].y, 8000]])
        var watch = NearbyWatch()
        let minute = 60.0
        assert(watch.arrivals(in: first, at: now).map(\.id) == ["c", "a"])  // nearest first, 10 nm counts as near
        assert(watch.arrivals(in: first, at: now + 29 * minute).isEmpty)  // still here
        assert(watch.arrivals(in: first, at: now + 58 * minute).isEmpty)  // staying counts from the last sighting
        assert(watch.arrivals(in: first, at: now + 88 * minute).count == 2)  // back after half an hour away
        let far = try decodePlanes(Data(#"{"ac":[{"hex":"e","dst":10.1,"dir":0}]}"#.utf8), now: now, known: [])
        assert(watch.arrivals(in: far, at: now).isEmpty)

        assert(announcement(for: []) == nil)
        assert(announcement(for: [first[0]])! == ("UAE1 is nearby", "A388, \(8000.formatted()) ft, 18.5 km away"))
        assert(announcement(for: first)! == ("2 planes nearby", "UAE1, A6-X"))

        func place(_ lat: Double, accuracy: Double) -> CLLocation {
            CLLocation(coordinate: .init(latitude: lat, longitude: 0), altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 0, timestamp: now)
        }
        let saved = place(51, accuracy: 0)  // 0.01 degrees is 1.1 km
        assert(!hasMoved(from: saved, to: place(51.01, accuracy: 50)))
        assert(hasMoved(from: saved, to: place(51.03, accuracy: 50)))
        assert(!hasMoved(from: saved, to: place(51.03, accuracy: 5000)))  // too rough to tell
        assert(!hasMoved(from: saved, to: place(52, accuracy: -1)))  // invalid
        assert(coordinates(.init(latitude: 40.64131, longitude: -73.77809)) == "40.6413° N, 73.7781° W")
        assert(coordinates(.init(latitude: -33.9399, longitude: 151.1753)) == "33.9399° S, 151.1753° E")
        print("checks ok")
    }
}
