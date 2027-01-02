// Checks taking photos out of a scan and putting photos in between (Core/PhotoSet.swift): every photo keeps its own
// light, LED number and place, the files follow, and undo puts everything back. Runs on macOS:
//   mkdir -p /tmp/ps && cp tools/photoset_test.swift /tmp/ps/main.swift &&
//   swiftc -O RelightCam/Core/*.swift RelightCam/Cloth/*.swift /tmp/ps/main.swift -o /tmp/ps/test && /tmp/ps/test /tmp/ps/out
import Foundation
import CoreGraphics

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print((ok ? "ok    " : "FAIL  ") + what)
    if !ok { failures += 1 }
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory() + "photoset")
let fm = FileManager.default
try? fm.removeItem(at: out)

func lamps(_ n: Int, _ name: String = "dome") -> LightPositions {
    let dirs = (0..<n).map { i -> [Double] in
        let a = Double(i) / Double(n) * 2 * Double.pi
        return [0.6 * cos(a), 0.6 * sin(a), 0.8]
    }
    return LightPositions(name: name, directions: dirs, imageNames: Array(repeating: nil, count: n))
}
func picture(_ url: URL, _ w: Int = 40, _ h: Int = 30, grey: UInt8 = 90) {
    try! ImageUtils.write(ImageUtils.makeImage(rgba: [UInt8](repeating: grey, count: w * h * 4), width: w, height: h)!, to: url)
}
func scan(_ n: Int, _ name: String) -> Project {
    let url = out.appendingPathComponent(name)
    try! fm.createDirectory(at: url.appendingPathComponent("frames"), withIntermediateDirectories: true)
    let p = Project(url: url, meta: ProjectMeta(name: name, created: Date(), source: "files"))
    for i in 0..<n {
        let f = String(format: "frame_%03d.jpg", i)
        picture(p.framesDir.appendingPathComponent(f))
        p.meta.frames.append(f)
    }
    p.meta.frameWidth = 40
    p.meta.frameHeight = 30
    p.save()
    return p
}
func staged(_ names: [String], _ w: Int = 40, _ h: Int = 30) -> StagedPhotos {
    var s = try! StagedPhotos()
    for (i, n) in names.enumerated() {
        let u = s.folder.appendingPathComponent("\(i).jpg")
        picture(u, w, h, grey: 200)
        s.photos.append(.init(url: u, original: n))
    }
    return s
}
func files(_ p: Project) -> [String] { ((try? fm.contentsOfDirectory(atPath: p.framesDir.path)) ?? []).sorted() }
func dir(_ p: Project, _ f: String) -> [Double]? { p.meta.frames.firstIndex(of: f).map { p.meta.highlights![$0].dir } }

// a dome of 10 LEDs, light file matched by order
let lp = lamps(10)
let p = scan(10, "dome")
try! p.applyLightFile(lp)
check(p.meta.ledOfEach == Array(0..<10) && p.meta.ledsGuessed == true, "a light file gives every photo its LED number")
p.meta.excluded = [1, 4, 8]
p.meta.compositeCount = 10
p.meta.rti = RTIMeta(basis: .ptm, width: 40, height: 30, lightsUsed: 7, date: Date(), seconds: 1)
check(!p.meta.photosChanged, "the RTI is up to date")
let before = p.meta

let gone = try! p.removePhotos([4, 6], lights: lp)
check(p.meta.frames.count == 8 && p.meta.excluded == [1, 6] && p.meta.compositeCount == nil, "two photos taken out; the left out ones are still the same photos")
check(dir(p, "frame_009.jpg")! == lp.directions[9] && dir(p, "frame_005.jpg")! == lp.directions[5], "the others keep their own light")
check(files(p).count == 8 && !files(p).contains("frame_004.jpg"), "their files are gone")
check(p.meta.photosChanged, "the RTI is out of date")
check(p.meta.freeLeds(at: 4, total: 10) == [4] && p.meta.freeLeds(at: 5, total: 10) == [6] && p.meta.freeLeds(at: 8, total: 10) == [], "the open places are LED 5 and LED 7")
check(Project.load(p.url)?.meta.frames == p.meta.frames, "and it is saved")
try! p.takeBack(gone)
check(p.meta.frames == before.frames && p.meta.excluded == before.excluded && p.meta.highlights == before.highlights && files(p).count == 10, "undo puts everything back")
check(!p.meta.photosChanged && !fm.fileExists(atPath: gone.folder.path), "then the RTI is up to date again")

// out, and another photo in the open place
try! p.removePhotos([4], lights: lp).settle()
check(p.meta.firstLED(for: 1, at: 4, led: nil, total: 10) == 4 && p.meta.firstLED(for: 1, at: 2, led: nil, total: 10) == nil, "one open place: no question which LED it was")
check(p.meta.firstLED(for: 2, at: 4, led: 4, total: 10) == nil, "two photos don't fit in one open place")
let added = try! p.addPhotos(staged(["IMG_1.JPG"]), at: 4, firstLED: 4, found: nil, lights: lp)
let new = added.added[0]
check(p.meta.frames[4] == new && p.meta.ledOfEach == Array(0..<10), "a photo in the open place belongs to that LED")
check(dir(p, new)! == lp.directions[4] && p.usableIndices.contains(4), "with its light")
check(new == "frame_010.jpg" && p.meta.originalNames?[new] == "IMG_1.JPG" && files(p).contains(new), "under a new name, with the old one written down")
let again = try! p.applyLightFile(lamps(10, "turned"))
check(again.matched == 10 && p.meta.ledOfEach == Array(0..<10), "another light file follows the LED numbers, not the order of the names")
try! p.takeBack(added)
check(p.meta.frames.count == 9 && !files(p).contains(new), "undo takes the new photo out again")
let short = try! p.applyLightFile(lp)
check(short.matched == 9 && dir(p, "frame_009.jpg")! == lp.directions[9], "a light file of the whole dome still fits a scan with a photo less")

// a dome scan that stopped early: the last LEDs have no photo
let e = scan(7, "early")
try! e.applyLightFile(lp)
check(e.usableIndices.count == 7 && dir(e, "frame_006.jpg")! == lp.directions[6] && e.meta.freeLeds(at: 7, total: 10) == [7, 8, 9], "fewer photos than LEDs: the last LEDs are open")

// a scan from the capture screen: LED numbers in another order than the photos
let c = scan(6, "capture")
c.meta.leds = Dictionary(uniqueKeysWithValues: c.meta.frames.enumerated().map { ($0.element, 5 - $0.offset) })
let byLED = try! c.applyLightFile(lp)
check(byLED.method == .leds && dir(c, "frame_000.jpg")! == lp.directions[5] && c.meta.ledsGuessed == nil, "the LED numbers of a capture go before the order")
try! c.addPhotos(staged(["x.jpg"]), at: 2, firstLED: nil, found: nil, lights: lp).settle()
check(c.usableIndices == [0, 1, 3, 4, 5, 6] && c.meta.ledOfEach == nil, "a photo without a direction is not used")
try! c.removePhotos([0], lights: lp).settle()
check(c.meta.leds?["frame_005.jpg"] == 0 && c.meta.leds?["frame_003.jpg"] == 2, "and doesn't disturb the LED numbers of the others")

// light from the sphere
let s = scan(4, "sphere")
s.meta.sphere = SphereCircle(cx: 10, cy: 10, r: 5)
s.meta.highlights = lamps(4).directions.map { Highlight(x: 1, y: 1, valid: true, dir: $0) }
let hit = Highlight(x: 2, y: 2, valid: true, dir: [0, 0, 1])
try! s.addPhotos(staged(["a.jpg", "b.jpg"]), at: 4, firstLED: nil, found: [hit, ProjectMeta.noLight], lights: nil).settle()
check(s.meta.leds == nil && s.usableIndices == [0, 1, 2, 3, 4], "sphere: a new photo gets the light that was found")

// what doesn't fit
do {
    _ = try s.addPhotos(staged(["tall.jpg"], 30, 40), at: 0, firstLED: nil, found: nil, lights: nil)
    check(false, "a photo of another shape is refused")
} catch { check(error.localizedDescription.hasPrefix("tall.jpg is 30 × 40") && s.meta.frames.count == 6 && files(s).count == 6, "a photo of another shape is refused") }
try! s.addPhotos(staged(["small.jpg"], 20, 15), at: 0, firstLED: nil, found: nil, lights: nil).settle()
check(s.meta.frames.count == 7, "a smaller copy of the same shape fits")

// everything out, then photos of another camera
let all = try! s.removePhotos(Array(0..<7), lights: nil)
check(s.meta.frames.isEmpty && files(s).isEmpty && s.meta.excluded.isEmpty, "all photos out")
all.settle()
try! s.addPhotos(staged(["n1.jpg", "n2.jpg"], 30, 40), at: 0, firstLED: nil, found: nil, lights: nil).settle()
check(s.meta.frameWidth == 30 && s.meta.sphere == nil && s.meta.highlights == nil && s.meta.frames == ["frame_000.jpg", "frame_001.jpg"], "then the scan starts again")
check(s.meta.newNames(["HEIC", ""]) == ["frame_002.heic", "frame_003.jpg"], "names don't repeat")

// the light file that a scan got its lights from
check(lp.covers(p.meta.highlights!) && !lamps(7).covers(p.meta.highlights!) && !lp.covers([]), "recognises the light file of a scan")

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
