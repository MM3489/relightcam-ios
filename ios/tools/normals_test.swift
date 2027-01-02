// Normals under the dome of 60 LEDs as it was built, on a made-up cloth whose slopes are known.
//   mkdir -p /tmp/nn && cp tools/normals_test.swift /tmp/nn/main.swift &&
//   swiftc -O RelightCam/Core/*.swift RelightCam/Cloth/*.swift /tmp/nn/main.swift -o /tmp/nn/test && /tmp/nn/test RelightCam/Capture/DomeDefault.lp.txt /tmp/nn/out
import Foundation
import CoreGraphics

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}
func f(_ v: Double, _ d: Int = 2) -> String { String(format: "%.\(d)f", v) }

let lp = try String(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]), encoding: .utf8)
let out = URL(fileURLWithPath: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "/tmp/normals-test")
try? FileManager.default.removeItem(at: out)
let leds = try LightPositions.parse(lp, name: "dome").directions

// photo: 120 × 160 mm; LEDs 137.7 mm from a point 8 mm above the cloth
let W = 432, H = 576, mm = 160.0 / Double(H), R = 137.7, up = 8.0

struct Scene { var truth: [[Double]]; var frames: [URL] }

/// Folds up to `steep` degrees with a fine rib on them; a little light comes from everywhere.
func scene(_ steep: Double) throws -> Scene {
    let t = tan(steep * .pi / 180)
    var truth: [[Double]] = [], albedo: [Double] = []
    for y in 0..<H {
        for x in 0..<W {
            let X = Double(x) / 3, Y = Double(y) / 3
            let fold: Double = t * sin(X / 12) * cos(Y / 31)
            let rib: Double = steep > 0 ? 0.15 * sin(X * 1.3) : 0
            let a: Double = fold + rib, b: Double = 0.6 * t * sin(Y / 15 + X / 40)
            let l: Double = (a * a + b * b + 1).squareRoot()
            truth.append([a / l, b / l, 1 / l])
            albedo.append(((x / 48) + (y / 48)) % 2 == 1 ? 0.35 : 0.22)
        }
    }
    let dir = out.appendingPathComponent("\(Int(steep))")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var frames: [URL] = []
    for (k, d) in leds.enumerated() {
        let q: Double = R * R - up * up * (1 - d[2] * d[2])
        let r: Double = up * d[2] + q.squareRoot()
        let lx = d[0] * r, ly = d[1] * r, lz = d[2] * r
        var px = [UInt8](repeating: 255, count: W * H * 4)
        for y in 0..<H {
            for x in 0..<W {
                let p = y * W + x, n = truth[p]
                let vx: Double = lx - (Double(x) + 0.5 - Double(W) / 2) * mm
                let vy: Double = ly + (Double(y) + 0.5 - Double(H) / 2) * mm
                let far: Double = vx * vx + vy * vy + lz * lz, dist = far.squareRoot()
                let towards: Double = vx * lx + vy * ly + lz * (lz - up)
                let facing: Double = max(0, towards / dist / R)
                let dot: Double = n[0] * vx + n[1] * vy + n[2] * lz
                let shade: Double = max(0, dot) / dist
                let light: Double = shade * facing * R * R / far + 0.01
                let v = UInt8((255 * ColorMath.encode(min(1, albedo[p] * light))).rounded())
                px[4 * p] = v; px[4 * p + 1] = v; px[4 * p + 2] = v
            }
        }
        let url = dir.appendingPathComponent(String(format: "frame_%03d.jpg", k))
        guard let image = ImageUtils.makeImage(rgba: px, width: W, height: H) else { fatalError("no image") }
        try ImageUtils.write(image, to: url, quality: 1)
        frames.append(url)
    }
    return Scene(truth: truth, frames: frames)
}

/// Median angle in degrees between the normals and the truth, which may be turned.
func error(_ s: Scene, light: LightField?, turn a: Double = 0) throws -> Double {
    let fit = try RTIBuilder.fit(frames: s.frames, lights: ScanJoin.turned(leds, a), basis: .ptm, width: W, height: H, light: light, turn: a) { _, _ in }
    return withExtendedLifetime(fit) {
        let n = fit.normals!, np = W * H
        var e: [Double] = []
        for p in 0..<np {
            let t = s.truth[p], x = Double(n[p]), y = Double(n[np + p]), z = Double(n[2 * np + p])
            let tx: Double = cos(a) * t[0] - sin(a) * t[1], ty: Double = sin(a) * t[0] + cos(a) * t[1]
            let dot: Double = x * tx + y * ty + z * t[2]
            let l: Double = (x * x + y * y + z * z).squareRoot()
            e.append(acos(min(1, dot / l)) * 180 / .pi)
        }
        return e.sorted()[np / 2]
    }
}

for (steep, before, after) in [(0.0, 8.0, 1.0), (35.0, 8.0, 3.0)] {
    let s = try scene(steep), light = LightField.estimate(s.frames, lights: leds)
    let scale = light?.dome?.scale ?? 0   // steep folds make it a little smaller
    check(abs(scale - 80 / R) < 0.08, "\(Int(steep))°: scale of the photo \(f(scale)), really \(f(80 / R))")
    let far = try error(s, light: nil), near = try error(s, light: light)
    check(far > before, "\(Int(steep))°: as if the light came from far away, the normals are \(f(far))° off")
    check(near < after, "\(Int(steep))°: with the real place of every LED \(f(near))°")
    if steep > 0 {
        let turned = try error(s, light: light, turn: 0.4)
        check(abs(turned - near) < 0.1, "a scan that was turned to join it with others: \(f(turned))°")
    }
}
print(failures == 0 ? "all passed" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
