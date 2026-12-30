import CoreLocation
import SceneKit
import SwiftUI
import UserNotifications

private let night = Color(red: 0.016, green: 0.020, blue: 0.036)

@main struct PlaneRadarApp: App {
    var body: some Scene {
        Window("Plane Radar", id: "radar") {
            RadarScreen().frame(minWidth: 300, maxWidth: .infinity, minHeight: 370, maxHeight: .infinity)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 340, height: 420)
    }
}

struct StageView: NSViewRepresentable {
    let stage: Stage
    func makeNSView(context: Context) -> SCNView { stage.view }
    func updateNSView(_ view: SCNView, context: Context) {}
}

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    func askPermission() async -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: .alert)) ?? false
    }

    func post(_ message: (title: String, body: String)) {
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // Without this, macOS hides the banner while the radar is the front app.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

/// Reports where the Mac is. Without permission nothing arrives, and the saved place stays in use.
final class Locator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var found: (CLLocation) -> Void = { _ in }

    func start(_ found: @escaping (CLLocation) -> Void) {
        self.found = found
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.delegate = self
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    // So allowing it later in System Settings works without reopening the app.
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        manager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        locations.last.map(found)
    }
}

struct RadarScreen: View {
    // The last known place. London Heathrow until the Mac is found, or you set it as the README shows.
    @AppStorage("lat") private var lat = 51.47
    @AppStorage("lon") private var lon = -0.45
    @AppStorage("range") private var range = 25
    @AppStorage("alerts") private var alerts = false
    @State private var locator = Locator()
    @State private var geocoder = CLGeocoder()
    @State private var place: CLLocation?  // exact, so shown but never saved
    @State private var city: String?
    @State private var cityPlace: CLLocation?  // where the city was looked up
    @State private var watch = NearbyWatch()
    @State private var alertsBlocked = false
    @State private var stage = Stage(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    @State private var planes: [Plane] = []
    @State private var now = Date.now
    @State private var online = true
    @State private var lockedID: String?
    @AppStorage("flat") private var flat = false
    @State private var moved = false
    @State private var dragStart: Stage.Pose?
    @State private var pinchStart: Stage.Pose?

    var body: some View {
        let target = selected(at: now)
        ZStack(alignment: .bottom) {
            StageView(stage: stage)
                .overlay {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { point in
                            let hit = stage.pick(point)
                            lock(hit == lockedID ? nil : hit)  // clicking the locked plane again lets go
                        }
                        .gesture(orbit)
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { stage.fit($0) }
                .accessibilityLabel("Radar showing \(visible(at: now).count) planes")
            VStack(spacing: 14) {
                readout(target)
                controls
            }
            .frame(maxWidth: 420).frame(maxWidth: .infinity)
            .padding(.horizontal, 18).padding(.bottom, 16).padding(.top, 34)
            .background(LinearGradient(colors: [night.opacity(0), night.opacity(0.92), night], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false))
        }
        .simultaneousGesture(pinch)
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 14) {
                status
                viewButtons
            }
            .padding(.trailing, 16).padding(.top, 9)
        }
        .overlay(alignment: .topLeading) { whereabouts }
        .background(LinearGradient(colors: [Color(red: 0.035, green: 0.045, blue: 0.085), night], startPoint: .top, endPoint: .center))
        .ignoresSafeArea()
        .onChange(of: range) { refresh(0.6) }
        .onChange(of: flat, initial: true) { recenter() }
        .task { await poll() }
        .task {
            locator.start { place in
                self.place = place
                Task { await nameCity(at: place) }
                guard hasMoved(from: CLLocation(latitude: lat, longitude: lon), to: place) else { return }
                // About 1 km is close enough, and adsb.fi never learns the exact spot.
                lat = (place.coordinate.latitude * 100).rounded() / 100
                lon = (place.coordinate.longitude * 100).rounded() / 100
            }
        }
        .task(id: alerts) { await keepAlerting() }
        .alert("Notifications are off for Plane Radar", isPresented: $alertsBlocked) {
            Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow them in System Settings, then press the bell again.")
        }
        .task {
            while !Task.isCancelled {
                refresh(1.1)  // slightly longer than the wait, so the glide never stalls
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: Data

    private func poll() async {
        var center: [Double] = []
        while !Task.isCancelled {
            do {
                let here = [lat, lon]
                let url = URL(string: "https://opendata.adsb.fi/api/v3/lat/\(here[0])/lon/\(here[1])/dist/100")!
                let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                planes = try decodePlanes(data, now: .now, known: here == center ? planes : [])  // trails are relative to you
                center = here
                online = true
                stage.ping()
                if alerts, let message = announcement(for: watch.arrivals(in: planes, at: .now)) { Notifier.shared.post(message) }
            } catch {
                online = false
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Runs for as long as the bell is on.
    private func keepAlerting() async {
        guard alerts else { return }
        guard await Notifier.shared.askPermission() else {
            alerts = false
            alertsBlocked = true
            return
        }
        watch = NearbyWatch()
        // Otherwise macOS slows the app down, and the alerts with it, once the window is covered.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Watching for nearby planes")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    /// Asks Apple for the city at the start and after each real move, since lookups are limited.
    private func nameCity(at place: CLLocation) async {
        if geocoder.isGeocoding { return }
        if let cityPlace, !hasMoved(from: cityPlace, to: place) { return }
        let found = try? await geocoder.reverseGeocodeLocation(place).first
        city = found?.locality ?? found?.administrativeArea
        cityPlace = found == nil ? nil : place  // failed, so the next update tries again
    }

    private func refresh(_ duration: Double) {
        now = .now
        let ahead = now.addingTimeInterval(duration)
        stage.show(visible(at: ahead), target: selected(at: now)?.id, range: Double(range), at: ahead, duration: duration)
    }

    private func recenter() {
        stage.recenter(flat: flat)
        moved = false
        refresh(0.5)
    }

    /// Locks onto a plane, or with nil goes back to following the nearest one.
    private func lock(_ id: String?) {
        lockedID = id
        refresh(0.3)
    }

    /// Planes in range with a fresh fix, nearest first.
    private func visible(at time: Date) -> [Plane] {
        planes.filter { time.timeIntervalSince($0.fixTime) < 60 && distance($0, time) <= Double(range) }
            .sorted { distance($0, time) < distance($1, time) }
    }

    private func distance(_ plane: Plane, _ time: Date) -> Double {
        let p = plane.position(at: time)
        return hypot(p.x, p.y)
    }

    private func selected(at time: Date) -> Plane? {
        let planes = visible(at: time)
        return planes.first { $0.id == lockedID } ?? planes.first
    }

    private var orbit: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { drag in
                let start = dragStart ?? stage.pose
                dragStart = start
                stage.drag(start, by: drag.translation)
                moved = stage.isMoved
            }
            .onEnded { _ in dragStart = nil }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { pinch in
                let start = pinchStart ?? stage.pose
                pinchStart = start
                stage.magnify(start, by: pinch.magnification, at: pinch.startLocation)
                moved = stage.isMoved
            }
            .onEnded { _ in
                pinchStart = nil
                refresh(0.3)  // plane sizes follow the zoom
            }
    }

    // MARK: Panels

    private var status: some View {
        HStack(spacing: 6) {
            Circle().fill(online ? .green : Color(nsColor: accent)).frame(width: 5, height: 5)
            Text(online ? "\(visible(at: now).count) in range" : "No signal, retrying")
        }
        .font(.system(size: 11, weight: .medium)).monospacedDigit()
        .foregroundStyle(.white.opacity(0.7))
    }

    @ViewBuilder private var whereabouts: some View {
        if let place {
            VStack(alignment: .leading, spacing: 2) {
                if let city { Text(city).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white) }
                Text(coordinates(place.coordinate)).font(.system(size: 10, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.7))
            }
            .lineLimit(1).frame(maxWidth: 170, alignment: .leading)
            .shadow(color: night, radius: 1.5).shadow(color: night, radius: 3)  // readable when a plane passes behind
            .padding(.leading, 18).padding(.top, 37)  // below the window buttons
            .accessibilityElement(children: .combine)
            .allowsHitTesting(false)
        }
    }

    private var viewButtons: some View {
        HStack(spacing: 6) {
            if moved {
                Button { recenter() } label: { chip(Image(systemName: "scope")) }
                    .accessibilityLabel("Recenter").help("Recenter")
            }
            Button { flat.toggle() } label: { chip(Text(flat ? "3D" : "2D")) }
                .accessibilityLabel(flat ? "Show the 3D globe" : "Show the flat map")
        }
        .buttonStyle(.plain)
    }

    private func chip(_ label: some View) -> some View {
        label.font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            .frame(width: 34, height: 24).background(.white.opacity(0.12), in: Capsule()).contentShape(Capsule())
    }

    private func readout(_ plane: Plane?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(plane?.callsign ?? "Clear sky").font(.system(size: 24, weight: .semibold)).tracking(-0.4)
                    .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
                Text(plane?.type ?? "").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                if plane != nil, plane?.id == lockedID {
                    Button { lock(nil) } label: {
                        Label("Unlock", systemImage: "xmark")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(nsColor: accent))
                            .padding(.horizontal, 10).frame(height: 24)
                            .background(Color(nsColor: accent).opacity(0.16), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Go back to the nearest plane (Esc)")
                } else if plane != nil {
                    Text("Nearest").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(height: 28)
            HStack(spacing: 0) {
                let climb = plane?.climb ?? 0
                stat("Altitude", plane?.altitude.map { Int($0).formatted() }, climb > 300 ? "ft ↑" : climb < -300 ? "ft ↓" : "ft")
                Spacer()
                stat("Speed", plane.map { "\(Int($0.speed))" }, "kt")
                Spacer()
                stat("Distance", plane.map { String(format: "%.1f", distance($0, now) * 1.852) }, "km")
                Spacer()
                stat("Heading", plane.map { "\(Int($0.track))°" }, "")
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func stat(_ label: String, _ value: String?, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value ?? "–").font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                Text(value == nil ? "" : unit).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
            }
            .fixedSize()
        }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach([10, 25, 50, 100], id: \.self) { miles in
                    Button { range = miles } label: {
                        Text("\(miles)").frame(width: 40, height: 22)
                            .background(range == miles ? .white : .clear, in: Capsule())
                            .foregroundStyle(range == miles ? .black : .white.opacity(0.65))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Range \(miles) nautical miles")
                    .accessibilityAddTraits(range == miles ? .isSelected : [])
                }
            }
            .padding(2)
            .background(.white.opacity(0.09), in: Capsule())
            Text("nm").foregroundStyle(.white.opacity(0.55))
            Spacer(minLength: 0)
            Button { alerts.toggle() } label: {
                Image(systemName: alerts ? "bell.fill" : "bell.slash").frame(width: 20, height: 22)
                    .foregroundStyle(alerts ? Color(nsColor: accent) : .white.opacity(0.65))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Alerts for nearby planes")
            .accessibilityAddTraits(alerts ? .isSelected : [])
            .help(alerts ? "Alerts are on for planes within 10 nm" : "Alert me when a plane comes within 10 nm")
            Link("adsb.fi", destination: URL(string: "https://adsb.fi")!).foregroundStyle(.white.opacity(0.55))
        }
        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
    }
}
