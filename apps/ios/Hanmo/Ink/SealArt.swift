import SceneKit
import UIKit

/// 印章: pictures of the seal and its paste as things, rendered ahead of time by
/// design/seal/make_art.py and kept in the app's Seals folder.
enum SealArt {
    private static var kept: [String: UIImage] = [:]

    static func picture(_ name: String) -> UIImage? {
        if let image = kept[name] { return image }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Seals"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        kept[name] = image
        return image
    }

    /// The top of a jade seal of this shape (width over height), seen from straight above, as it
    /// is while it is held down on the paper: the stone sloped in on four sides to a flat top,
    /// with a bridge across it for the cord and the cord's tassel lying toward the hand.
    static func top(aspect: Double) -> CGImage? {
        picture(aspect < 0.75 ? "stone-top-tall" : "stone-top")?.cgImage
    }

    /// A seal held to show its face, the whole stone lying away behind it.
    struct Face {
        /// The stone with its face bare.
        let bare: UIImage
        /// The face with paste on it: a piece of the same picture, and where it sits in the
        /// whole, in shares of the whole from its top left.
        let pasted: UIImage
        let pastedFrame: CGRect
        /// Where the corners of the print fall in the picture (the print's top left, top
        /// right, bottom right, bottom left), in the same shares. The face reads backward, so
        /// they do not run the way a picture's corners do.
        let corners: [CGPoint]
        /// Nothing is cut in the face of this picture: it is the stone alone, and what is cut
        /// in the seal is laid over it.
        var plain = false
    }

    static func face(of seal: Seal) -> Face? {
        if let kept = faces[seal.id] { return kept }
        // Only the seals the app comes with have a picture of their own.
        if !seal.made, let own = face(named: seal.id) {
            faces[seal.id] = own
            return own
        }
        guard let url = seal.faceURL, let print = UIImage(contentsOfFile: url.path) else { return nil }
        let name = print.size.width < print.size.height * 0.75 ? "blank-tall" : "blank"
        guard var bare = face(named: name) else { return nil }
        bare.plain = true
        faces[seal.id] = bare
        return bare
    }

    private static func face(named name: String) -> Face? {
        if let kept = faces["#" + name] { return kept }
        struct Place: Decodable {
            let corners: [[Double]]
            let on: [Double]
        }
        guard let bare = picture("face-\(name)"), let pasted = picture("face-\(name)-on"),
              let url = Bundle.main.url(forResource: "face-\(name)", withExtension: "json", subdirectory: "Seals"),
              let data = try? Data(contentsOf: url), let place = try? JSONDecoder().decode(Place.self, from: data),
              place.corners.count == 4, place.corners.allSatisfy({ $0.count == 2 }), place.on.count == 4 else { return nil }
        let face = Face(bare: bare, pasted: pasted,
                        pastedFrame: CGRect(x: place.on[0], y: place.on[1], width: place.on[2], height: place.on[3]),
                        corners: place.corners.map { CGPoint(x: $0[0], y: $0[1]) })
        faces["#" + name] = face
        return face
    }
    private static var faces: [String: Face] = [:]

    /// The seal lying on its side, its face to the left.
    static var side: UIImage? { picture("stone-side") }
    /// 印泥盒: the porcelain box of paste with its lid off, from above.
    static var pasteBox: UIImage? { picture("paste-box") }
}

extension SealArt {
    /// Whether there is a stone with sides to show, rather than pictures of one.
    static let solid = Bundle.main.url(forResource: "stone-model", withExtension: "bin", subdirectory: "Seals") != nil
}

extension SealArt {
    /// The stone as a shape to turn: three corners to a triangle, a picture wrapped round it
    /// with the light already in it.
    static func model(aspect: Double) -> SCNGeometry? {
        let name = aspect < 0.75 ? "stone-model-tall" : "stone-model"
        let step = 5 * MemoryLayout<Float32>.size
        guard let url = Bundle.main.url(forResource: name, withExtension: "bin", subdirectory: "Seals"),
              let data = try? Data(contentsOf: url), data.count >= 4 else { return nil }
        let count = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard count > 0, data.count >= 4 + count * step, let skin = picture(name) else { return nil }
        let body = data.subdata(in: 4..<(4 + count * step))
        let places = SCNGeometrySource(data: body, semantic: .vertex, vectorCount: count, usesFloatComponents: true,
                                       componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: step)
        let wrap = SCNGeometrySource(data: body, semantic: .texcoord, vectorCount: count, usesFloatComponents: true,
                                     componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 12, dataStride: step)
        let shape = SCNGeometry(sources: [places, wrap],
                                elements: [SCNGeometryElement(indices: (0..<UInt32(count)).map { $0 }, primitiveType: .triangles)])
        let stuff = SCNMaterial()
        stuff.lightingModel = .constant
        stuff.diffuse.contents = skin
        stuff.diffuse.mipFilter = .linear
        shape.materials = [stuff]
        return shape
    }
}

/// The stone itself, over everything, while it is away from where its picture is held to show
/// its face: it leaves there as the picture has it, turns to stand on its face under the eye
/// on the sheet, and comes back the same way.
final class SealStoneView: SCNView {
    /// How long the stone looks in its picture, for what it would be seen flat on.
    private static let heldLength: Float = 0.86
    private let stone = SCNNode()
    private let eye = SCNNode()
    private let lens = SCNCamera()
    private var shown: Bool?
    /// The face as it now is, cut and with what paste is on it, on the foot of the stone.
    private let foot = SCNNode()
    private var footShown: UIImage?

    init() {
        super.init(frame: .zero, options: nil)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        antialiasingMode = .multisampling4X
        let scene = SCNScene()
        scene.rootNode.addChildNode(stone)
        // It looks out from under the stone: turned over, so that seen from there it reads as
        // it was drawn, and a hair below the stone's own foot.
        foot.simdOrientation = simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0))
        foot.simdPosition = SIMD3(0, 0, -0.004)
        stone.addChildNode(foot)
        // Flat on: a point of the scene is a point of the screen, wherever on it the stone is.
        lens.usesOrthographicProjection = true
        lens.zNear = 1
        lens.zFar = 8000
        eye.camera = lens
        eye.position = SCNVector3(0, 0, 4000)
        scene.rootNode.addChildNode(eye)
        self.scene = scene
        pointOfView = eye
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        lens.orthographicScale = Double(max(bounds.height, 1) / 2)
    }

    /// Whether there is a stone of this shape to show.
    @discardableResult
    func take(aspect: Double) -> Bool {
        let tall = aspect < 0.75
        if shown != tall {
            stone.geometry = SealArt.model(aspect: aspect)
            shown = tall
            let plane = SCNPlane(width: tall ? 0.5 : 1, height: 1)
            let stuff = SCNMaterial()
            stuff.lightingModel = .constant
            stuff.diffuse.contents = footShown
            plane.materials = [stuff]
            foot.geometry = plane
        }
        return stone.geometry != nil
    }

    /// The face to show under the stone: `SealHand.faceImage`.
    func show(face: UIImage?) {
        guard face !== footShown else { return }
        footShown = face
        foot.geometry?.firstMaterial?.diffuse.contents = face
    }

    /// How the stone is held where its picture shows its face: turned, sized and placed so
    /// that the four corners of its face fall on `corners` (the print's top left, top right,
    /// bottom right, bottom left, in this view's points), the stone running away up to the
    /// right behind it. The picture was taken from far off, so it is as good as flat.
    private func held(corners c: [CGPoint]) -> (turn: simd_quatf, at: SIMD3<Float>, scale: Float)? {
        guard c.count == 4, let wide = (foot.geometry as? SCNPlane).map({ Float($0.width) }), wide > 0 else { return nil }
        func place(_ p: CGPoint) -> SIMD2<Float> {
            SIMD2(Float(p.x - bounds.width / 2), Float(bounds.height / 2 - p.y))
        }
        let q = c.map(place)
        // Where a step along the face's width and one up it go on the screen.
        let a = ((q[1] - q[0]) + (q[2] - q[3])) / 2 / wide
        let b = ((q[0] - q[3]) + (q[1] - q[2])) / 2
        // And how far each goes toward the eye, which the picture does not show: both steps
        // are as long as each other and square to each other.
        let aa = simd_dot(a, a), bb = simd_dot(b, b), ab = simd_dot(a, b)
        let u = ((bb - aa) + ((bb - aa) * (bb - aa) + 4 * ab * ab).squareRoot()) / 2
        let scale = (aa + u).squareRoot()
        guard scale > 1e-3 else { return nil }
        var best: (turn: simd_quatf, at: SIMD3<Float>, scale: Float)?
        for sign: Float in [1, -1] {
            let za = sign * max(0, u).squareRoot()
            let zb = abs(za) > 1e-6 ? -ab / za : sign * max(0, aa - bb).squareRoot()
            let x = SIMD3(a.x, a.y, za) / scale, y = SIMD3(b.x, b.y, zb) / scale
            let z = simd_cross(x, y)
            // Of the two ways round, the one with the stone going off to the right.
            guard best == nil || z.x > 0 else { continue }
            let middle = (q[0] + q[1] + q[2] + q[3]) / 4
            best = (simd_quatf(simd_float3x3(simd_normalize(x), simd_normalize(simd_cross(z, x)), simd_normalize(z))),
                    SIMD3(middle.x, middle.y, 0), scale)
        }
        return best
    }

    /// `corners` is where the corners of its face fall where it is held (see `held`) and `at`
    /// where it stands when it has gone, its face `height` high there, all in this view's
    /// points. `fly` 0…1 is how far it has come from the one to the other. `down` 0…1 is how
    /// far it is pressed in; `tilt` which way it is rocked, x to the right and y down the
    /// screen, each -1…1.
    func pose(corners: [CGPoint], at: CGPoint, height: CGFloat, tilt: SIMD2<Float>, down: Float, fly: Float) {
        guard let held = held(corners: corners) else { return }
        let e = fly * fly * (3 - 2 * fly)
        // It turns about the middle of its face, its head going the way of the lean.
        let standing = simd_quatf(angle: tilt.y * 0.08, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: tilt.x * 0.08, axis: SIMD3(0, 1, 0))
        let to = SIMD3(Float(at.x - bounds.width / 2), Float(bounds.height / 2 - at.y), 0)
        let standingScale = Float(height) * (1 - 0.05 * down)
        // Up toward the eye on the way, as a hand carries it.
        let lift = 1 + 0.25 * sin(.pi * e)
        stone.simdOrientation = simd_slerp(held.turn, standing, e)
        stone.simdPosition = simd_mix(held.at, to, SIMD3(repeating: e))
        let scale = (held.scale + (standingScale - held.scale) * e) * lift
        // The picture, taken from nearer, has the stone shorter as it runs away from the eye.
        stone.simdScale = SIMD3(scale, scale, scale * (Self.heldLength + (1 - Self.heldLength) * e))
    }
}
