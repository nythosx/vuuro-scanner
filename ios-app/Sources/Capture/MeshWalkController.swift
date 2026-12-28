import SceneKit
import UIKit
import simd

final class MeshWalkController: NSObject {
    static let gestureName = "meshWalk"
    static let ringName = "meshWalkRing"

    private weak var view: SCNView?
    private weak var cameraNode: SCNNode?
    private(set) var isActive = false
    private var plan = MeshWalkPlan()
    private var pose = MeshWalk.Pose(stand: SIMD3<Float>(0, 0, 0), yaw: 0, pitch: 0)
    private var fieldOfView: Float = MeshWalk.fieldOfViewDefault
    private var pinchStartFieldOfView: Float = MeshWalk.fieldOfViewDefault
    private var lastPan: CGPoint = .zero
    private var farM: Float = 100
    private let ring: SCNNode = MeshWalkController.makeRing()

    func attach(to view: SCNView, cameraNode: SCNNode) {
        if self.view === view, self.cameraNode === cameraNode { return }
        if let old = self.view {
            for recognizer in old.gestureRecognizers ?? [] where recognizer.name == Self.gestureName {
                old.removeGestureRecognizer(recognizer)
            }
        }
        self.view = view
        self.cameraNode = cameraNode
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        for recognizer in [pan, pinch, tap] as [UIGestureRecognizer] {
            recognizer.name = Self.gestureName
            recognizer.isEnabled = isActive
            view.addGestureRecognizer(recognizer)
        }
    }

    func begin(plan: MeshWalkPlan, orbitTarget: SIMD3<Float>, center: SIMD3<Float>, boundsMin: SIMD3<Float>, boundsMax: SIMD3<Float>) -> Bool {
        guard let view, let cameraNode, let scene = view.scene else { return false }
        self.plan = plan
        let size = boundsMax - boundsMin
        farM = max(simd_length(size) * 2, 10)
        var stand: SIMD3<Float>
        if let planned = plan.startStand(near: orbitTarget) ?? plan.startStand(near: center) {
            stand = planned
        } else {
            let floorY = meshFloorBelow(SIMD3<Float>(orbitTarget.x, boundsMax.y + 1, orbitTarget.z), drop: size.y + 2) ?? boundsMin.y
            stand = SIMD3<Float>(orbitTarget.x, floorY, orbitTarget.z)
        }
        stand = MeshWalk.clearance(stand, allowed: { plan.allows($0) }) { [weak self] origin, direction in
            self?.wallDistance(from: origin, direction: direction, far: MeshWalk.wallGapM)
        }
        let yaw: Float
        if plan.isEmpty {
            let front = cameraNode.simdWorldFront
            yaw = MeshWalk.yaw(looking: front) ?? 0
        } else {
            yaw = MeshWalk.openYaw(stand: stand, far: farM) { [weak self] origin, direction in
                self?.wallDistance(from: origin, direction: direction, far: self?.farM ?? 100)
            }
        }
        pose = MeshWalk.Pose(stand: stand, yaw: yaw, pitch: MeshWalk.startPitch)
        fieldOfView = MeshWalk.fieldOfViewDefault
        applyFieldOfView()
        ring.removeAllActions()
        ring.isHidden = true
        if ring.parent !== scene.rootNode {
            ring.removeFromParentNode()
            scene.rootNode.addChildNode(ring)
        }
        isActive = true
        setRecognizersEnabled(true)
        show(animated: false)
        return true
    }

    func end() {
        isActive = false
        setRecognizersEnabled(false)
        ring.removeAllActions()
        ring.isHidden = true
        ring.removeFromParentNode()
        lastPan = .zero
        plan = MeshWalkPlan()
    }

    private func setRecognizersEnabled(_ enabled: Bool) {
        for recognizer in view?.gestureRecognizers ?? [] where recognizer.name == Self.gestureName {
            recognizer.isEnabled = enabled
        }
    }

    func viewportChanged() {
        guard isActive else { return }
        applyFieldOfView()
    }

    private var viewFieldOfView: Float {
        guard let view, view.bounds.height > 0 else { return MeshWalk.clampedFieldOfView(fieldOfView) }
        return MeshWalk.viewFieldOfView(fieldOfView, aspect: Float(view.bounds.width / view.bounds.height))
    }

    private func applyFieldOfView() {
        cameraNode?.camera?.projectionDirection = .vertical
        cameraNode?.camera?.fieldOfView = CGFloat(viewFieldOfView)
    }

    private func show(animated: Bool) {
        guard let cameraNode else { return }
        let eye = pose.eye
        let ahead = eye + MeshWalk.forward(yaw: pose.yaw, pitch: pose.pitch)
        if animated {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = MeshWalk.glideSeconds
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        }
        cameraNode.simdWorldPosition = eye
        cameraNode.look(at: SCNVector3(ahead.x, ahead.y, ahead.z))
        if animated {
            SCNTransaction.commit()
        }
    }

    private func wallDistance(from origin: SIMD3<Float>, direction: SIMD3<Float>, far: Float) -> Float? {
        if !plan.isEmpty {
            return plan.hit(origin: origin, direction: direction, maxDistance: far).map { $0.distance }
        }
        return meshHits(from: origin, to: origin + direction * far).first.map { simd_distance($0.point, origin) }
    }

    private func meshFloorBelow(_ origin: SIMD3<Float>, drop: Float) -> Float? {
        meshHits(from: origin, to: origin - SIMD3<Float>(0, drop, 0))
            .sorted { $0.point.y > $1.point.y }
            .first { MeshWalk.isFloor($0.normal) }
            .map { $0.point.y }
    }

    private func floorBelow(_ origin: SIMD3<Float>) -> Float? {
        if !plan.isEmpty, let y = plan.floorBelow(x: origin.x, z: origin.z, fromY: origin.y, drop: MeshWalk.nearDropM) {
            return y
        }
        return meshFloorBelow(origin, drop: MeshWalk.nearDropM)
    }

    private func meshHits(from start: SIMD3<Float>, to end: SIMD3<Float>) -> [MeshWalk.SurfaceHit] {
        guard let scene = view?.scene else { return [] }
        let options: [String: Any] = [
            SCNHitTestOption.searchMode.rawValue: SCNHitTestSearchMode.all.rawValue,
            SCNHitTestOption.ignoreHiddenNodes.rawValue: true
        ]
        return scene.rootNode.hitTestWithSegment(from: SCNVector3(start.x, start.y, start.z), to: SCNVector3(end.x, end.y, end.z), options: options)
            .filter { !isRing($0.node) && DollhouseCamera.isVisible($0.node, geometryIndex: $0.geometryIndex) }
            .map { Self.surfaceHit($0, from: start) }
            .sorted { $0.distance < $1.distance }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard isActive, let view = gesture.view else { return }
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            lastPan = translation
        case .changed:
            let dx = Float(translation.x - lastPan.x)
            let dy = Float(translation.y - lastPan.y)
            lastPan = translation
            let rate = MeshWalk.radiansPerPoint(fieldOfViewDeg: viewFieldOfView, viewHeight: Float(view.bounds.height))
            pose = MeshWalk.looked(pose, dragX: dx, dragY: dy, radiansPerPoint: rate)
            show(animated: false)
        default:
            lastPan = .zero
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard isActive else { return }
        switch gesture.state {
        case .began:
            pinchStartFieldOfView = fieldOfView
        case .changed:
            let scale = Float(gesture.scale)
            guard scale.isFinite, scale > 0.01 else { return }
            fieldOfView = MeshWalk.clampedFieldOfView(pinchStartFieldOfView / scale)
            applyFieldOfView()
        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard isActive, let view = gesture.view as? SCNView else { return }
        let location = gesture.location(in: view)
        let near = view.unprojectPoint(SCNVector3(Float(location.x), Float(location.y), 0))
        let far = view.unprojectPoint(SCNVector3(Float(location.x), Float(location.y), 1))
        let origin = SIMD3<Float>(Float(near.x), Float(near.y), Float(near.z))
        let span = SIMD3<Float>(Float(far.x), Float(far.y), Float(far.z)) - origin
        let length = simd_length(span)
        guard length.isFinite, length > 1e-6 else { return }
        let direction = span / length
        let surface: MeshWalk.SurfaceHit
        if let planned = plan.hit(origin: origin, direction: direction, maxDistance: MeshWalk.reachM * 2) {
            surface = MeshWalk.SurfaceHit(point: planned.point, normal: planned.normal, distance: planned.distance, furniture: planned.kind == .furniture)
        } else if let meshed = meshHits(from: origin, to: origin + direction * min(length, MeshWalk.reachM * 2)).first {
            surface = meshed
        } else {
            return
        }
        showRing(on: surface)
        let walkPlan = plan
        guard let stand = MeshWalk.stand(for: surface, standY: pose.stand.y, camera: origin, floorBelow: { [weak self] point in self?.floorBelow(point) }),
              walkPlan.allows(stand) else { return }
        pose.stand = MeshWalk.clearance(stand, allowed: { walkPlan.allows($0) }) { [weak self] from, toward in
            self?.wallDistance(from: from, direction: toward, far: MeshWalk.wallGapM)
        }
        show(animated: true)
    }

    private func isRing(_ node: SCNNode) -> Bool {
        var current: SCNNode? = node
        while let link = current {
            if link === ring { return true }
            current = link.parent
        }
        return false
    }

    private func showRing(on surface: MeshWalk.SurfaceHit) {
        let length = simd_length(surface.normal)
        let normal = length > 1e-6 ? surface.normal / length : SIMD3<Float>(0, 1, 0)
        let scale = MeshWalk.ringScale(distance: surface.distance)
        ring.removeAllActions()
        ring.simdWorldPosition = surface.point + normal * MeshWalk.ringLiftM
        ring.simdWorldOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: normal)
        ring.simdScale = SIMD3<Float>(repeating: scale)
        ring.opacity = 1
        ring.isHidden = false
        ring.runAction(.sequence([
            .wait(duration: MeshWalk.ringHoldSeconds),
            .fadeOut(duration: 0.25),
            .hide()
        ]))
    }

    private static func surfaceHit(_ hit: SCNHitTestResult, from start: SIMD3<Float>) -> MeshWalk.SurfaceHit {
        let point = hit.worldCoordinates
        let normal = hit.worldNormal
        let at = SIMD3<Float>(Float(point.x), Float(point.y), Float(point.z))
        return MeshWalk.SurfaceHit(
            point: at,
            normal: SIMD3<Float>(Float(normal.x), Float(normal.y), Float(normal.z)),
            distance: simd_distance(at, start),
            furniture: false
        )
    }

    private static func makeRing() -> SCNNode {
        let node = SCNNode()
        node.name = ringName
        node.isHidden = true
        let shade = SCNTube(innerRadius: 0.2, outerRadius: 0.235, height: 0.002)
        shade.radialSegmentCount = 48
        shade.firstMaterial = ringMaterial(UIColor(red: 0.11, green: 0.11, blue: 0.17, alpha: 0.55))
        let light = SCNTube(innerRadius: 0.15, outerRadius: 0.2, height: 0.002)
        light.radialSegmentCount = 48
        light.firstMaterial = ringMaterial(UIColor(white: 1, alpha: 0.95))
        let dot = SCNCylinder(radius: 0.04, height: 0.002)
        dot.radialSegmentCount = 20
        dot.firstMaterial = ringMaterial(UIColor(white: 1, alpha: 1))
        for geometry in [shade, light, dot] as [SCNGeometry] {
            let child = SCNNode(geometry: geometry)
            child.renderingOrder = 100
            node.addChildNode(child)
        }
        return node
    }

    private static func ringMaterial(_ color: UIColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.lightingModel = .constant
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        material.isDoubleSided = true
        return material
    }
}
