@preconcurrency import SceneKit

let accent = NSColor(srgbRed: 1.0, green: 0.48, blue: 0.27, alpha: 1)
private let globeRadius = 2.4
private let eyeDistance = 4.5
private let home = SIMD2(0.0, -0.36)  // looks a little low, which leaves room for the text

/// The 3D scene: a globe with you at the top. One unit along the ground is the radar's range; north is -z.
@MainActor final class Stage {
    typealias Pose = (yaw: Double, tilt: Double, zoom: Double, pan: SIMD2<Double>)
    private struct Look: Hashable { let isHelicopter, isMilitary, isTarget: Bool }
    private struct Craft { let id: String; let holder, body, stem, trail: SCNNode }

    let view = SCNView()
    private let yawNode = SCNNode(), tiltNode = SCNNode(), eye = SCNNode()
    private let ground = SCNMaterial()
    private let animated: Bool
    private var crafts: [String: Craft] = [:]
    private var size = CGSize(width: 340, height: 420)
    private(set) var pose: Pose = (0, 0.8, 1, home)
    private var isFlat = false
    private var models: [Look: SCNNode] = [:]

    init(animated: Bool) {
        self.animated = animated
        let scene = SCNScene()
        view.scene = scene
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 30

        eye.camera = SCNCamera()
        fit(size)
        eye.camera!.wantsHDR = true
        eye.camera!.wantsExposureAdaptation = false
        eye.camera!.bloomIntensity = 0.5
        eye.camera!.bloomThreshold = 0.8
        eye.camera!.bloomBlurRadius = 8
        scene.rootNode.addChildNode(yawNode)
        yawNode.addChildNode(tiltNode)
        tiltNode.addChildNode(eye)
        view.pointOfView = eye

        // The lamps hang off the camera, so planes stay well lit from every side.
        for (color, power, x, y) in [(NSColor.white, 900.0, -0.9, -0.5), (NSColor(srgbRed: 0.35, green: 0.6, blue: 1, alpha: 1), 700, 0.5, 2.4)] {
            let lamp = SCNNode()
            lamp.light = SCNLight()
            lamp.light!.type = .directional
            lamp.light!.color = color
            lamp.light!.intensity = power
            lamp.eulerAngles = SCNVector3(x, y, 0)
            yawNode.addChildNode(lamp)
        }

        buildGlobe(in: scene.rootNode)
    }

    // MARK: Camera

    /// Keeps everything a 340 x 420 window shows in view, whatever the window's shape.
    func fit(_ size: CGSize) {
        self.size = size
        aim()
    }

    /// Back to the starting view, in 3D or as a flat map seen from straight above.
    func recenter(flat: Bool) {
        isFlat = flat
        yawNode.eulerAngles.y = pose.yaw.remainder(dividingBy: 2 * .pi)  // the short way round
        pose = start
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.5 : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        aim()
        SCNTransaction.commit()
    }

    var isMoved: Bool { pose != start }

    /// Continues a drag that began at an earlier pose: turns the globe, or slides the flat map.
    func drag(_ from: Pose, by move: CGSize) {
        if isFlat {
            pose.pan = limit(from.pan - SIMD2(move.width, -move.height) * unit / pose.zoom)
        } else {
            let grip = max(pose.zoom, 1)  // turn slower up close
            pose.yaw = from.yaw - move.width * 0.008 / grip
            pose.tilt = min(max(from.tilt + move.height * 0.006 / grip, 0.6), 1.2)
        }
        aim()
    }

    /// Continues a pinch that began at an earlier pose, keeping the spot under the pointer in place.
    func magnify(_ from: Pose, by amount: Double, at point: CGPoint) {
        pose.zoom = min(max(from.zoom * amount, 0.6), 6)
        let spot = SIMD2(point.x - size.width / 2, size.height / 2 - point.y) * unit
        pose.pan = limit(from.pan + spot * (1 / from.zoom - 1 / pose.zoom))
        aim()
    }

    private var start: Pose { (0, isFlat ? .pi / 2 : 0.8, 1, home) }
    private var isWide: Bool { size.width * 420 > size.height * 340 }
    /// Half of what the camera sees at zoom 1, per unit of distance, along its fitted side.
    private var halfView: Double { isWide ? 0.378 : 0.306 }
    /// Scene units per point on screen at zoom 1.
    private var unit: Double { 2 * halfView * eyeDistance / (isWide ? size.height : size.width) }

    private func limit(_ pan: SIMD2<Double>) -> SIMD2<Double> {
        // The globe cannot slide at normal size, so zooming out recentres it. The flat map always can.
        let roam = isFlat ? 1 : 1.4 * max(1 - 1 / pose.zoom, 0)
        return simd_clamp(pan, home - roam, home + roam)
    }

    private func aim() {
        yawNode.eulerAngles.y = pose.yaw
        tiltNode.eulerAngles.x = -pose.tilt
        eye.camera!.projectionDirection = isWide ? .vertical : .horizontal
        eye.camera!.fieldOfView = 2 * atan(halfView / pose.zoom) * 180 / .pi
        eye.position = SCNVector3(pose.pan.x, pose.pan.y, eyeDistance)
    }

    // MARK: Live planes

    /// Glides every plane to where it will be at `time`, `duration` seconds from now.
    func show(_ planes: [Plane], target: String?, range: Double, at time: Date, duration: Double) {
        /// Which way is up at a plane's position, and how high it is.
        func place(_ p: SIMD3<Double>) -> (up: SIMD3<Float>, height: Double) {
            let away = hypot(p.x, p.y), angle = away / range / globeRadius, side = away > 0 ? sin(angle) / away : 0
            return (SIMD3(Float(p.x * side), Float(cos(angle)), Float(-p.y * side)), isFlat ? 0.03 : max(p.z, 0) / 40_000 * 0.5 + 0.03)
        }
        func point(_ p: SIMD3<Double>) -> SIMD3<Float> {
            let (up, height) = place(p)
            return up * Float(globeRadius + height) - [0, Float(globeRadius), 0]
        }
        var gone = crafts
        // Planes grow slower than the map does, so zooming in pulls a crowd apart.
        let size = Float((planes.count > 15 ? 0.115 : 0.15) / pow(max(pose.zoom, 1), 0.7))
        for plane in planes {
            // A new look, such as becoming the target, is a new key, so the change cross-fades by itself.
            let isTarget = plane.id == target, look = Look(isHelicopter: plane.isHelicopter, isMilitary: plane.isMilitary, isTarget: isTarget)
            let key = "\(plane.id) \(look)", isNew = crafts[key] == nil
            let craft = crafts[key] ?? makeCraft(plane.id, look)
            crafts[key] = craft
            gone[key] = nil

            let (up, height) = place(plane.position(at: time))
            SCNTransaction.begin()
            SCNTransaction.animationDuration = isNew ? 0 : duration
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .linear)
            craft.holder.simdPosition = up * Float(globeRadius) - [0, Float(globeRadius), 0]
            craft.holder.simdOrientation = simd_quatf(from: [0, 1, 0], to: up)
            craft.body.position.y = height
            craft.body.simdOrientation = simd_quatf(angle: Float(-plane.track * .pi / 180), axis: [0, 1, 0])
                * simd_quatf(angle: Float(min(max(plane.climb / 2500, -1), 1) * 0.25), axis: [1, 0, 0])
            craft.body.simdScale = SIMD3(repeating: isTarget ? size * 1.5 : size)
            craft.stem.scale.y = height
            craft.stem.position.y = height / 2
            SCNTransaction.commit()

            let past = plane.trail.filter { hypot($0.x, $0.y) <= range }.map(point)
            craft.trail.geometry = ribbon(past + [point(plane.position(at: .now))], isTarget)
        }
        for (key, craft) in gone {
            crafts[key] = nil
            for node in [craft.holder, craft.trail] { node.runAction(.sequence([.fadeOut(duration: 0.4), .removeFromParentNode()])) }
        }
    }

    /// The plane drawn closest to a point given from the view's top left corner.
    func pick(_ point: CGPoint) -> String? {
        var best: (id: String, away: CGFloat)?
        for craft in crafts.values {
            let spot = view.projectPoint(craft.body.presentation.worldPosition)
            let away = hypot(spot.x - point.x, view.bounds.height - spot.y - point.y)
            if away < best?.away ?? 14 { best = (craft.id, away) }
        }
        return best?.id
    }

    /// Sends one pulse of light outwards over the ground.
    func ping() {
        guard animated else { return }
        view.scene!.rootNode.runAction(.customAction(duration: 2.6) { [ground] _, elapsed in
            let progress = elapsed / 2.6
            ground.setValue(1.5 * (1 - pow(1 - progress, 2)), forKey: "ping")
        }, forKey: "ping")
    }

    private func makeCraft(_ id: String, _ look: Look) -> Craft {
        let isTarget = look.isTarget, shared = models[look] ?? model(look)
        models[look] = shared
        let craft = Craft(id: id, holder: SCNNode(), body: shared.clone(),
                          stem: SCNNode(geometry: SCNCylinder(radius: isTarget ? 0.004 : 0.0022, height: 1)), trail: SCNNode())
        craft.stem.geometry!.materials = [light(isTarget ? accent : NSColor(white: 0.42, alpha: 1), isTarget ? 0.8 : 0.5)]
        let foot = SCNNode(geometry: SCNCylinder(radius: isTarget ? 0.018 : 0.009, height: 0.002))
        foot.geometry!.materials = [light(isTarget ? accent : .white, isTarget ? 1 : 0.5)]
        for node in [craft.body, craft.stem, foot] { craft.holder.addChildNode(node) }
        for node in [craft.holder, craft.trail] {
            node.opacity = 0
            node.runAction(.fadeIn(duration: 0.4))
            view.scene!.rootNode.addChildNode(node)
        }
        return craft
    }

    // MARK: Models

    private func buildGlobe(in root: SCNNode) {
        func ball(_ radius: Double, _ material: SCNMaterial) {
            let sphere = SCNSphere(radius: radius)
            sphere.segmentCount = 200
            sphere.materials = [material]
            let node = SCNNode(geometry: sphere)
            node.position.y = -globeRadius
            root.addChildNode(node)
        }

        // `r` is the distance from you along the ground: 1 is the edge of the range.
        ground.lightingModel = .constant
        ground.setValue(2.0, forKey: "ping")
        ground.shaderModifiers = [.fragment: """
        #pragma arguments
        float ping;
        #pragma body
        float3 spot = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 up = normalize(spot + float3(0.0, \(globeRadius), 0.0));
        float r = acos(clamp(up.y, -1.0, 1.0)) * \(globeRadius);
        float turn = atan2(up.x, -up.z) / (2.0 * M_PI_F);

        float row = floor(r / 0.05 + 0.5);
        float count = max(1.0, floor(2.0 * M_PI_F * row + 0.5));
        float across = (fract(turn * count + 0.5) - 0.5) / count * 2.0 * M_PI_F * r;
        float dots = 1.0 - smoothstep(0.0045, 0.0085, length(float2(across, r - row * 0.05)));

        float hair = fwidth(r);
        float edge = 1.0 - smoothstep(0.6 * hair, 1.8 * hair, abs(r - 1.0));
        float half_way = 1.0 - smoothstep(0.4 * hair, 1.5 * hair, abs(r - 0.5));
        float inside = 1.0 - smoothstep(0.98, 1.35, r);
        float wave = exp(-pow((r - ping) / 0.10, 2.0)) * (1.0 - smoothstep(0.7, 1.4, ping));
        float you = 1.0 - smoothstep(0.014, 0.020, r);
        float rim = pow(1.0 - saturate(dot(normalize(_surface.normal), normalize(_surface.view))), 3.5);

        float3 blue = float3(0.16, 0.42, 1.0);
        float3 color = float3(0.006, 0.010, 0.022) + blue * 0.05 * exp(-r * r * 1.6);
        color += float3(0.55, 0.72, 1.0) * dots * (0.10 + 0.24 * inside + 1.1 * wave);
        color += blue * (0.10 * wave + 0.75 * edge + 0.22 * half_way + 0.9 * rim);
        color += float3(1.0) * you;
        _output.color = float4(color, 1.0);
        """]
        ball(globeRadius, ground)

        // A thin shell of light around the horizon, seen from its inside.
        let air = light(.white, 1)
        air.isDoubleSided = false
        air.cullMode = .front
        air.shaderModifiers = [.fragment: """
        float glow = saturate(abs(dot(normalize(_surface.normal), normalize(_surface.view))) / 0.30);
        glow = 0.55 * pow(glow, 3.0);
        _output.color = float4(float3(0.16, 0.42, 1.0) * glow, glow);
        """]
        ball(globeRadius * 1.045, air)

        let north = SCNText(string: "N", extrusionDepth: 0)
        north.font = .systemFont(ofSize: 1, weight: .semibold)
        north.flatness = 0.02
        north.materials = [light(.white, 0.6)]
        let sign = SCNNode(geometry: north), angle = 1.07 / globeRadius
        sign.scale = SCNVector3(0.075, 0.075, 0.075)
        sign.pivot = SCNMatrix4MakeTranslation((north.boundingBox.min.x + north.boundingBox.max.x) / 2, 0, 0)
        sign.position = SCNVector3(0, globeRadius * (cos(angle) - 1) + 0.01, -globeRadius * sin(angle))
        sign.constraints = [SCNBillboardConstraint()]
        root.addChildNode(sign)
    }

    /// Unlit, see-through light that adds to whatever is behind it.
    private func light(_ color: NSColor, _ strength: Double) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color
        material.transparency = strength
        material.blendMode = .add
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        return material
    }

    /// Nose towards -z, one unit long.
    private func model(_ look: Look) -> SCNNode {
        let color = look.isTarget ? accent : look.isMilitary ? NSColor(srgbRed: 0.45, green: 0.90, blue: 0.55, alpha: 1) : NSColor(srgbRed: 0.90, green: 0.94, blue: 1, alpha: 1)
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = color
        material.specular.contents = NSColor(white: 0.5, alpha: 1)
        material.emission.contents = color
        material.emission.intensity = 0.35
        // Drawn flat: x is right, y is forward and z is up.
        func shape(_ points: [(Double, Double)]) -> SCNNode {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: points[0].0, y: points[0].1))
            for point in points.dropFirst() { path.line(to: NSPoint(x: point.0, y: point.1)) }
            path.close()
            return SCNNode(geometry: SCNShape(path: path, extrusionDepth: 0.02))
        }
        func pair(_ points: [(Double, Double)]) -> [SCNNode] { [shape(points), shape(points.map { (-$0.0, $0.1) })] }
        func fin(_ points: [(Double, Double)], x: Double = 0) -> SCNNode {
            let fin = shape(points)
            fin.eulerAngles.y = -.pi / 2
            fin.position.x = x
            return fin
        }
        func tube(_ radius: Double, _ length: Double, y: Double) -> SCNNode {
            let tube = SCNNode(geometry: SCNCapsule(capRadius: radius, height: length))
            tube.position.y = y
            return tube
        }

        var parts: [SCNNode]
        if look.isHelicopter {
            let blades = [-1.0, 1].map { turn in
                let blade = SCNNode(geometry: SCNBox(width: 0.055, height: 1, length: 0.015, chamferRadius: 0))
                blade.position = SCNVector3(0, 0.12, 0.17)
                blade.eulerAngles.z = turn * .pi / 4
                return blade
            }
            parts = [tube(0.13, 0.5, y: 0.14), tube(0.032, 0.55, y: -0.26), fin([(0, -0.38), (0.17, -0.5), (0.17, -0.56), (0, -0.52)])]
                + pair([(0, -0.40), (0.15, -0.43), (0.15, -0.49), (0, -0.49)]) + blades
        } else if look.isMilitary {
            let tail = [(0.0, -0.18), (0.15, -0.36), (0.15, -0.43), (0.0, -0.40)]
            parts = [tube(0.05, 0.8, y: 0.06), fin(tail, x: 0.11), fin(tail, x: -0.11)]
                + pair([(0, 0.50), (0.06, 0.28), (0.12, 0.10), (0.46, -0.22), (0.46, -0.31), (0.17, -0.29), (0.24, -0.45), (0.22, -0.50), (0, -0.40)])
        } else {
            parts = [tube(0.048, 1, y: 0), fin([(0, -0.26), (0.2, -0.46), (0.2, -0.52), (0, -0.47)])]
                + pair([(0, 0.20), (0.50, -0.17), (0.50, -0.23), (0, -0.08)]) + pair([(0, -0.33), (0.20, -0.47), (0.20, -0.51), (0, -0.45)])
        }

        let frame = SCNNode()
        frame.eulerAngles.x = -.pi / 2
        for part in parts {
            part.geometry!.materials = [material]
            frame.addChildNode(part)
        }
        let model = SCNNode()
        model.addChildNode(frame)
        return model
    }

    /// A trail that widens towards the plane.
    private func ribbon(_ points: [SIMD3<Float>], _ isTarget: Bool) -> SCNGeometry? {
        guard points.count > 1 else { return nil }
        var corners: [SCNVector3] = []
        for (index, point) in points.enumerated() {
            let along = points[min(index + 1, points.count - 1)] - points[max(index - 1, 0)]
            let side = SIMD3(along.z, 0, -along.x) / max(hypot(along.x, along.z), 1e-6)
            let half = side * (isTarget ? 0.010 : 0.006) * Float(index) / Float(points.count - 1)
            corners += [SCNVector3(point + half), SCNVector3(point - half)]
        }
        let strip = SCNGeometryElement(indices: corners.indices.map(Int32.init), primitiveType: .triangleStrip)
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: corners)], elements: [strip])
        geometry.materials = [light(isTarget ? accent : NSColor(white: 0.6, alpha: 1), isTarget ? 0.8 : 0.5)]
        return geometry
    }
}
