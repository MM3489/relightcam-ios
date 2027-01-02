import Foundation

/// Normals and albedo of the cloth, for LEDs that are close to the cloth. Plain photometric stereo takes the light to come from the same
/// direction everywhere in the photo, and reads the photo's values as amounts of light. In a dome with its LEDs 14 cm
/// away both are wrong: on a flat worktop the normals were 16° off. Here every pixel gets its own direction to each
/// LED, and the photos are read as linear light, already evened out for the distance (LightField).
///
/// A matt pixel with normal n then has brightness / height of the LED = ρ (n · d) / d.z, with d the direction to the
/// LED. This is solved with least squares in every pixel. Each photo counts for as much light as the pixel got in it,
/// so photos in which it lies in the shadow don't pull the normal, and neither does stray light far from a low LED.
///
/// ρ is the albedo: how much light the cloth itself reflects, without the shading. It is as bright as the cloth would be
/// in a photo with an LED straight above it, so it is relative: the exposure of the photos is in it. Its colour is the
/// average over the photos, with the same weights.
final class NearNormals {
    private let dome: LightField.Dome
    private let width: Int, height: Int
    private let cosine: Double, sine: Double
    /// five planes with the sums of vv, v and 1, where (u, v) is the slope towards the LED, and of red and blue
    private let sums: UnsafeMutablePointer<Float>
    /// three planes: the sums of uu, uv and u, and in the end red, green and blue of the albedo (sRGB, can be more than 1)
    private let albedo: UnsafeMutablePointer<Float>
    /// three planes: the sums on the other side of the equations (su, sv, s), and in the end x, y and z of the normals
    private let normals: UnsafeMutablePointer<Float>
    private let ownNormals: Bool

    private static let steps = 8192
    private static let top: Float = 3.4   // evened out, a spot can be brighter than white (see ColorCorrector)
    private static let linear: [Float] = (0...(steps + 1)).map { i -> Float in
        let v: Double = Double(i) * Double(top) / Double(steps)
        return Float(ColorMath.decode(v))
    }
    private static let bytes: [Float] = PalletReader.decodeTable.map { Float($0) }

    /// `turn`: how far the light directions were turned (radians) to lie the same way as those of other scans.
    /// Without a `dome`, the light comes from far away: from the same direction all over the photo.
    /// `normals`, `albedo`: room for 3 × width × height values each, all 0. The normals can be left out.
    init(dome: LightField.Dome?, width: Int, height: Int, turn: Double,
         normals: UnsafeMutablePointer<Float>?, albedo: UnsafeMutablePointer<Float>) {
        self.dome = dome ?? LightField.Dome([0, 0, 0, 0])
        self.width = width
        self.height = height
        self.albedo = albedo
        ownNormals = normals == nil
        self.normals = normals ?? .allocate(capacity: 3 * width * height)
        if normals == nil { self.normals.initialize(repeating: 0, count: 3 * width * height) }
        cosine = cos(turn)
        sine = sin(turn)
        sums = .allocate(capacity: 5 * width * height)
        sums.initialize(repeating: 0, count: 5 * width * height)
    }

    deinit {
        sums.deallocate()
        if ownNormals { normals.deallocate() }
    }

    private static func luminance(_ r: Float, _ g: Float, _ b: Float) -> Float {
        let warm: Float = 0.2126 * r + 0.7152 * g
        return warm + 0.0722 * b
    }

    /// `planes`: red, green and blue of a photo (sRGB, 1 = white), evened out; `rgba`: the photo itself.
    func add(light turned: [Double], planes: UnsafePointer<Float>, rgba: UnsafePointer<UInt8>) {
        let w = width, h = height, n = w * h, half = Double(max(w, h)) / 2
        // the light as seen in the photo itself
        let lx: Double = cosine * turned[0] + sine * turned[1]
        let ly: Double = cosine * turned[1] - sine * turned[0]
        let light = [lx, ly, turned[2]]
        let up = Float(max(0.05, turned[2]))
        // the slope towards the LED changes evenly over the photo
        func slope(_ x: Double, _ y: Double) -> (Double, Double) {
            let d = dome.direction(light, x, y)
            let z: Double = max(0.05, d[2])
            return (d[0] / z, d[1] / z)
        }
        let middle = slope(0, 0)
        let du: Double = (slope(1, 0).0 - middle.0) / half
        let dv: Double = (slope(0, 1).1 - middle.1) / half
        let left = Float(middle.0 + du * (0.5 - Double(w) / 2)), across = Float(du)
        let sums = self.sums, normals = self.normals, albedo = self.albedo
        let scale = Float(Self.steps) / Self.top, last = Float(Self.steps)

        Self.linear.withUnsafeBufferPointer { table in
            Self.bytes.withUnsafeBufferPointer { bytes in
                func linear(_ v: Float) -> Float {
                    let x: Float = max(0, min(last, v * scale))
                    let j = Int(x)
                    let a: Float = table[j], b: Float = table[j + 1]
                    return a + (b - a) * (x - Float(j))
                }
                DispatchQueue.concurrentPerform(iterations: h) { row in
                    let v = Float(middle.1 + dv * (Double(h) / 2 - Double(row) - 0.5))
                    for x in 0..<w {
                        let p = row * w + x
                        let red: Float = linear(planes[p]), green: Float = linear(planes[n + p]), blue: Float = linear(planes[2 * n + p])
                        let lit = Self.luminance(red, green, blue)
                        if lit < 1e-5 { continue }
                        let real = Self.luminance(bytes[Int(rgba[4 * p])], bytes[Int(rgba[4 * p + 1])], bytes[Int(rgba[4 * p + 2])])
                        let u: Float = left + across * Float(x)
                        let much: Float = real * real
                        let k: Float = much * up / lit
                        let ku: Float = k * u, kv: Float = k * v
                        albedo[p] += ku * u
                        albedo[n + p] += ku * v
                        albedo[2 * n + p] += ku
                        sums[p] += kv * v
                        sums[n + p] += kv
                        sums[2 * n + p] += k
                        let each: Float = much / lit
                        sums[3 * n + p] += each * red
                        sums[4 * n + p] += each * blue
                        normals[p] += much * u
                        normals[n + p] += much * v
                        normals[2 * n + p] += much
                    }
                }
            }
        }
    }

    /// Turns the sums into normals, as long as the cloth is light, and into the albedo.
    func solve() {
        let w = width, n = width * height, sums = self.sums, normals = self.normals, albedo = self.albedo
        let cosine = self.cosine, sine = self.sine
        DispatchQueue.concurrentPerform(iterations: height) { row in
            for p in (row * w)..<((row + 1) * w) {
                let uu = Double(albedo[p]), uv = Double(albedo[n + p]), u = Double(albedo[2 * n + p])
                let vv = Double(sums[p]), v = Double(sums[n + p]), one = Double(sums[2 * n + p])
                let su = Double(normals[p]), sv = Double(normals[n + p]), s = Double(normals[2 * n + p])
                let e: Double = 1e-5 * (uu + vv + one) + 1e-12
                let a: Double = uu + e, d: Double = vv + e, g: Double = one + e
                // the inverse of the symmetric matrix (a uv u, uv d v, u v g)
                let A: Double = d * g - v * v
                let B: Double = u * v - uv * g
                let C: Double = uv * v - u * d
                let D: Double = a * g - u * u
                let E: Double = uv * u - a * v
                let F: Double = a * d - uv * uv
                let det: Double = a * A + uv * B + u * C
                let nx: Double = (A * su + B * sv + C * s) / det
                let ny: Double = (B * su + D * sv + E * s) / det
                let nz: Double = (C * su + E * sv + F * s) / det
                normals[p] = Float(cosine * nx - sine * ny)
                normals[n + p] = Float(sine * nx + cosine * ny)
                normals[2 * n + p] = Float(nz)
                let rho: Double = (nx * nx + ny * ny + nz * nz).squareRoot()
                let red: Double = s > 0 ? Double(sums[3 * n + p]) / s : 1
                let blue: Double = s > 0 ? Double(sums[4 * n + p]) / s : 1
                let rest: Double = 1 - 0.2126 * red - 0.0722 * blue
                let green: Double = max(0, rest) / 0.7152
                albedo[p] = Float(ColorMath.encode(rho * red))
                albedo[n + p] = Float(ColorMath.encode(rho * green))
                albedo[2 * n + p] = Float(ColorMath.encode(rho * blue))
            }
        }
    }
}
