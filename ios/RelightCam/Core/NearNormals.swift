import Foundation

/// Normals for LEDs that are close to the cloth. Plain photometric stereo takes the light to come from the same
/// direction everywhere in the photo, and reads the photo's values as amounts of light. In a dome with its LEDs 14 cm
/// away both are wrong: on a flat worktop the normals were 16° off. Here every pixel gets its own direction to each
/// LED, and the photos are read as linear light, already evened out for the distance (LightField).
///
/// A matt pixel with normal n then has brightness / height of the LED = ρ (n · d) / d.z, with d the direction to the
/// LED. This is solved with least squares in every pixel. Each photo counts for as much light as the pixel got in it,
/// so photos in which it lies in the shadow don't pull the normal, and neither does stray light far from a low LED.
final class NearNormals {
    private let dome: LightField.Dome
    private let width: Int, height: Int
    private let cosine: Double, sine: Double
    /// six planes with the sums of uu, uv, u, vv, v and 1, where (u, v) is the slope towards the LED
    private let sums: UnsafeMutablePointer<Float>
    /// three planes: the sums on the other side of the equations (su, sv, s), and in the end x, y and z of the normals
    private let output: UnsafeMutablePointer<Float>

    private static let steps = 8192
    private static let top: Float = 3.4   // evened out, a spot can be brighter than white (see ColorCorrector)
    private static let linear: [Float] = (0...(steps + 1)).map { i -> Float in
        let v: Double = Double(i) * Double(top) / Double(steps)
        return Float(ColorMath.decode(v))
    }
    private static let bytes: [Float] = PalletReader.decodeTable.map { Float($0) }

    /// `turn`: how far the light directions were turned (radians) to lie the same way as those of other scans.
    /// `output`: room for 3 × width × height values, all 0.
    init(dome: LightField.Dome, width: Int, height: Int, turn: Double, output: UnsafeMutablePointer<Float>) {
        self.dome = dome
        self.width = width
        self.height = height
        self.output = output
        cosine = cos(turn)
        sine = sin(turn)
        sums = .allocate(capacity: 6 * width * height)
        sums.initialize(repeating: 0, count: 6 * width * height)
    }

    deinit { sums.deallocate() }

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
            return (d[0] / d[2], d[1] / d[2])
        }
        let middle = slope(0, 0)
        let du: Double = (slope(1, 0).0 - middle.0) / half
        let dv: Double = (slope(0, 1).1 - middle.1) / half
        let left = Float(middle.0 + du * (0.5 - Double(w) / 2)), across = Float(du)
        let sums = self.sums, output = self.output, scale = Float(Self.steps) / Self.top, last = Float(Self.steps)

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
                        let lit = Self.luminance(linear(planes[p]), linear(planes[n + p]), linear(planes[2 * n + p]))
                        if lit < 1e-5 { continue }
                        let real = Self.luminance(bytes[Int(rgba[4 * p])], bytes[Int(rgba[4 * p + 1])], bytes[Int(rgba[4 * p + 2])])
                        let u: Float = left + across * Float(x)
                        let much: Float = real * real
                        let k: Float = much * up / lit
                        let ku: Float = k * u, kv: Float = k * v
                        sums[p] += ku * u
                        sums[n + p] += ku * v
                        sums[2 * n + p] += ku
                        sums[3 * n + p] += kv * v
                        sums[4 * n + p] += kv
                        sums[5 * n + p] += k
                        output[p] += much * u
                        output[n + p] += much * v
                        output[2 * n + p] += much
                    }
                }
            }
        }
    }

    /// Turns the sums in `output` into normals, as long as the cloth is light.
    func solve() {
        let w = width, n = width * height, sums = self.sums, output = self.output
        let cosine = self.cosine, sine = self.sine
        DispatchQueue.concurrentPerform(iterations: height) { row in
            for p in (row * w)..<((row + 1) * w) {
                let uu = Double(sums[p]), uv = Double(sums[n + p]), u = Double(sums[2 * n + p])
                let vv = Double(sums[3 * n + p]), v = Double(sums[4 * n + p]), one = Double(sums[5 * n + p])
                let su = Double(output[p]), sv = Double(output[n + p]), s = Double(output[2 * n + p])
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
                output[p] = Float(cosine * nx - sine * ny)
                output[n + p] = Float(sine * nx + cosine * ny)
                output[2 * n + p] = Float(nz)
            }
        }
    }
}
