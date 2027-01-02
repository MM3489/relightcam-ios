import Foundation
import CoreGraphics

/// Where the light comes from when a finger moves over the picture, as on the website (lib/viewer.js).
enum LightAim {
    /// How far the light goes down from straight above: about to the lowest LEDs of the dome. Closer to the cloth
    /// there are no photos to go by, and everything turns flat and dark.
    static let lowest = 70 * Double.pi / 180

    /// Straight above in the middle, and lower in even steps towards the edges. Nearly the whole picture counts,
    /// also when it is much higher than wide, as on an iPhone. x right, y up, z towards the viewer.
    static func direction(at p: CGPoint, in size: CGSize) -> SIMD3<Float> {
        let w = Double(size.width), h = Double(size.height)
        guard w > 0, h > 0 else { return SIMD3<Float>(0, 0, 1) }
        let m: Double = 1.35 * min(w, h)
        let dx: Double = (Double(p.x) - w / 2) / (0.475 * min(w, m))
        let dy: Double = (h / 2 - Double(p.y)) / (0.475 * min(h, m))
        let r: Double = (dx * dx + dy * dy).squareRoot()
        guard r > 1e-6 else { return SIMD3<Float>(0, 0, 1) }
        let angle: Double = min(1, r) * lowest
        let k: Double = sin(angle) / r
        return SIMD3<Float>(Float(dx * k), Float(dy * k), Float(cos(angle)))
    }
}
