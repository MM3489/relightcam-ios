// Normals and albedo under the dome of 60 LEDs as it was built, on a made-up cloth whose slopes are known.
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

struct Scene { var truth: [[Double]]; var albedo: [Double]; var frames: [URL] }
let tint = [1, 0.7, 0.45]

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
                for c in 0..<3 {
                    let v: Double = min(1, tint[c] * albedo[p] * light)
                    px[4 * p + c] = UInt8((255 * ColorMath.encode(v)).rounded())
                }
            }
        }
        let url = dir.appendingPathComponent(String(format: "frame_%03d.jpg", k))
        guard let image = ImageUtils.makeImage(rgba: px, width: W, height: H) else { fatalError("no image") }
        try ImageUtils.write(image, to: url, quality: 1)
        frames.append(url)
    }
    return Scene(truth: truth, albedo: albedo, frames: frames)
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

/// How far the albedo of 90 % of the cloth is off, after one factor (the exposure) for the whole picture and all colours.
func colourError(_ s: Scene, _ fit: RTIFit) -> Double {
    let a = fit.albedo!, np = W * H
    func ratio(_ c: Int, _ p: Int) -> Double { ColorMath.decode(Double(a[c * np + p])) / (s.albedo[p] * tint[c]) }
    let middle: Double = (0..<np).map { ratio(1, $0) }.sorted()[np / 2]
    return withExtendedLifetime(fit) {
        (0..<3).map { c -> Double in (0..<np).map { abs(ratio(c, $0) / middle - 1) }.sorted()[np * 9 / 10] }.max()!
    }
}

for (steep, before, after, colour) in [(0.0, 8.0, 1.0, 0.03), (35.0, 8.0, 3.0, 0.08)] {
    let s = try scene(steep), light = LightField.estimate(s.frames, lights: leds)
    let scale = light?.dome?.scale ?? 0   // steep folds make it a little smaller
    check(abs(scale - 80 / R) < 0.08, "\(Int(steep))°: scale of the photo \(f(scale)), really \(f(80 / R))")
    let far = try error(s, light: nil), near = try error(s, light: light)
    check(far > before, "\(Int(steep))°: as if the light came from far away, the normals are \(f(far))° off")
    check(near < after, "\(Int(steep))°: with the real place of every LED \(f(near))°")
    let fit = try RTIBuilder.fit(frames: s.frames, lights: leds, basis: .ptm, width: W, height: H, light: light) { _, _ in }
    let off = colourError(s, fit)
    check(off < colour, "\(Int(steep))°: 90 % of the albedo is within \(f(off * 100, 1)) %")
    if steep > 0 {
        let turned = try error(s, light: light, turn: 0.4)
        check(abs(turned - near) < 0.1, "a scan that was turned to join it with others: \(f(turned))°")
    }
}
// lights from far away, one of them level with the cloth: no dome is known, but there is an albedo without holes
do {
    let s = try scene(0)
    var lights = leds
    lights[0] = [1, 0, 0]
    let fit = try RTIBuilder.fit(frames: s.frames, lights: lights, basis: .ptm, width: W, height: H) { _, _ in }
    let whole = withExtendedLifetime(fit) { (0..<(3 * W * H)).allSatisfy { fit.albedo![$0].isFinite && fit.normals![$0].isFinite } }
    check(whole, "without a dome there is an albedo too")
}

var bright = [Float](repeating: 0, count: 300)
var picture = [UInt8](repeating: 255, count: 400)
func top(_ v: Float) -> UInt8 {
    for i in 0..<300 { bright[i] = v * (1 - Float(i % 100) / 200) }
    bright.withUnsafeBufferPointer { RTIBuilder.albedoPicture($0.baseAddress!, count: 100, into: &picture) }
    return picture[0]
}
check(top(0.8) == 204 && top(1.5) >= 254, "the albedo picture only gets darker when it would not fit")

// the size of a PNG: signature, header (13 bytes), an older size, the end
let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8) + [UInt8](repeating: 1, count: 17)
let end: [UInt8] = [0, 0, 0, 0] + Array("IEND".utf8) + [0xAE, 0x42, 0x60, 0x82]
let sized = [UInt8](PNGScale.add(to: Data(png + end), mmPerPixel: 0.1))
// 10000 pixels per metre, and the checksum that zlib gives
let chunk: [UInt8] = [0, 0, 0, 9] + Array("pHYs".utf8) + [0, 0, 0x27, 0x10, 0, 0, 0x27, 0x10, 1] + [0x94, 0x69, 0x51, 0x19]
check(sized == png + chunk + end, "a PNG gets its size right after the header")
check([UInt8](PNGScale.add(to: Data(sized), mmPerPixel: 0.1)) == sized, "and never twice")
check([UInt8](PNGScale.add(to: Data(png + end), mmPerPixel: nil)) == png + end, "no size, no DPI")

print(failures == 0 ? "all passed" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
