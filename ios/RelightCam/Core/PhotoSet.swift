import Foundation

// Taking photos out of a scan and putting photos in between. Everything that is kept per photo moves along: the
// light direction, the LED number, and whether the photo is left out. The same rules as on the website.

/// A photo that is put in a scan.
struct NewPhoto {
    var name: String
    var led: Int?
    var light: Highlight?
}

extension ProjectMeta {
    static let noLight = Highlight(x: 0, y: 0, valid: false, dir: [0, 0, 1])

    var hasLights: Bool { !frames.isEmpty && highlights?.count == frames.count }

    /// The photos an RTI would be made from now.
    var photosInUse: [String] {
        guard hasLights, let hs = highlights else { return [] }
        let out = Set(excluded)
        return frames.indices.filter { hs[$0].valid && !out.contains($0) }.map { frames[$0] }
    }

    /// Before the first change: which photos the RTI was made from, so it is clear when it is out of date.
    mutating func rememberRTI() {
        guard let r = rti, r.photos == nil, hasLights else { return }
        let now = photosInUse
        rti?.photos = now
    }

    /// The RTI was made from other photos than the ones that are used now.
    var photosChanged: Bool {
        guard let was = rti?.photos else { return false }
        return was != photosInUse
    }

    /// The LED (from 0) of every photo, or nil when they aren't all known.
    var ledOfEach: [Int]? {
        guard !frames.isEmpty, let leds else { return nil }
        let all = frames.compactMap { leds[$0] }
        return all.count == frames.count ? all : nil
    }

    /// Scans with a light file but without LED numbers: these are written down before the order changes, so that every
    /// photo keeps its own LED. LED n is line n of the light file; without that file, photo n.
    mutating func keepLeds(_ lights: LightPositions?) {
        guard lightsFrom != nil, hasLights, let hs = highlights, !frames.contains(where: { leds?[$0] != nil }) else { return }
        var found: [String: Int] = [:]
        if let lights {
            var free = Array(lights.directions.indices)
            for (i, f) in frames.enumerated() where hs[i].valid {
                guard let k = free.firstIndex(where: { LightPositions.same(lights.directions[$0], hs[i].dir) }) else { continue }
                found[f] = free.remove(at: k)
            }
        } else {
            for (i, f) in frames.enumerated() { found[f] = i }
        }
        guard !found.isEmpty else { return }
        leds = found
        ledsGuessed = true
    }

    /// Takes the photos at these places out of the scan. Returns their names, whose files can go.
    mutating func removePhotos(_ places: [Int], lights: LightPositions? = nil) -> [String] {
        rememberRTI()
        keepLeds(lights)
        let gone = Set(places), out = Set(excluded)
        let stay = frames.indices.filter { !gone.contains($0) }
        let names = frames.indices.filter { gone.contains($0) }.map { frames[$0] }
        if let hs = highlights, hs.count == frames.count { highlights = stay.map { hs[$0] } }
        excluded = stay.enumerated().filter { out.contains($0.element) }.map { $0.offset }
        frames = stay.map { frames[$0] }
        for n in names {
            leds?[n] = nil
            originalNames?[n] = nil
        }
        compositeCount = nil // the combined picture of all photos has to be made again
        return names
    }

    /// LEDs without a photo between the photos at place − 1 and place; `total` = LEDs of the dome, when known.
    /// Photos without an LED number are passed over.
    func freeLeds(at place: Int, total: Int) -> [Int] {
        guard let leds, frames.contains(where: { leds[$0] != nil }) else { return [] }
        let before = frames[..<place].last { leds[$0] != nil }.flatMap { leds[$0] }
        let after = frames[place...].first { leds[$0] != nil }.flatMap { leds[$0] }
        let from = before.map { $0 + 1 } ?? 0, to = after ?? total
        return from < to ? Array(from..<to) : []
    }

    /// The LED of the first of `count` new photos at this place, when there is only one way to fill the open places.
    /// `led`: the open place that was tapped.
    func firstLED(for count: Int, at place: Int, led: Int?, total: Int) -> Int? {
        let free = freeLeds(at: place, total: total)
        if let led, let k = free.firstIndex(of: led) { return count <= free.count - k ? led : nil }
        return free.count == count ? free.first : nil
    }

    /// Puts photos in the scan before the photo at `place` (the number of photos = at the end). A photo without a
    /// light has no direction yet.
    mutating func insertPhotos(_ photos: [NewPhoto], at place: Int, lights: LightPositions? = nil) {
        rememberRTI()
        keepLeds(lights)
        if hasLights { highlights?.insert(contentsOf: photos.map { $0.light ?? Self.noLight }, at: place) }
        frames.insert(contentsOf: photos.map { $0.name }, at: place)
        excluded = excluded.map { $0 >= place ? $0 + photos.count : $0 }
        for p in photos {
            guard let led = p.led else { continue }
            if leds == nil { leds = [:] }
            leds?[p.name] = led
        }
        compositeCount = nil
    }

    /// Names for new photos with these extensions: the next free frame_000, whatever the extension of the others.
    func newNames(_ extensions: [String]) -> [String] {
        let used = Set(frames.map { ($0 as NSString).deletingPathExtension.lowercased() })
        var k = frames.count
        return extensions.map { ext in
            while used.contains(String(format: "frame_%03d", k)) { k += 1 }
            defer { k += 1 }
            return String(format: "frame_%03d", k) + "." + (ext.isEmpty ? "jpg" : ext.lowercased())
        }
    }
}

extension LightPositions {
    static func same(_ a: [Double], _ b: [Double]) -> Bool {
        a.count == 3 && b.count == 3 && zip(a, b).allSatisfy { ($0 - $1).magnitude < 1e-4 }
    }

    /// Did these photos get their light from this file?
    func covers(_ lights: [Highlight]) -> Bool {
        let valid = lights.filter { $0.valid }
        let known = valid.filter { h in directions.contains { Self.same($0, h.dir) } }
        return !valid.isEmpty && known.count * 2 > valid.count
    }
}

/// New photos in a folder of their own, before they go into a scan.
struct StagedPhotos {
    struct Photo {
        var url: URL
        /// the name it had in Files
        var original: String?
    }
    let folder: URL
    var photos: [Photo] = []

    init() throws { folder = try Self.emptyFolder() }

    static func emptyFolder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photos-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func discard() { try? FileManager.default.removeItem(at: folder) }

    enum Misfit: LocalizedError {
        case unreadable(String)
        case otherShape(String, Int, Int, Int, Int)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name):
                return "\(name) can't be read. Nothing was added."
            case .otherShape(let name, let w, let h, let fw, let fh):
                return "\(name) is \(w) × \(h) and the photos of this scan are \(fw) × \(fh). A photo only fits when the camera, its zoom and its position were the same. Nothing was added."
            }
        }
    }

    /// Checks that the photos have the shape of those in the scan, and returns the size of the first one.
    /// `width` 0: the scan has no photos yet.
    func check(width: Int, height: Int) throws -> (width: Int, height: Int) {
        var size = (width: width, height: height), first: (width: Int, height: Int)?
        for (i, p) in photos.enumerated() {
            let name = p.original ?? "Photo \(i + 1)"
            guard let s = ImageUtils.orientedSize(of: p.url), s.width > 0, s.height > 0 else { throw Misfit.unreadable(name) }
            if first == nil { first = s }
            if size.width == 0 || size.height == 0 { size = s }
            let ratio = Double(s.width) * Double(size.height) / (Double(s.height) * Double(size.width))
            if (ratio - 1).magnitude > 0.005 { throw Misfit.otherShape(name, s.width, s.height, size.width, size.height) }
        }
        return first ?? size
    }
}

/// The last change of the photos of a scan, with all that is needed to take it back.
struct PhotoChange: Identifiable {
    let id = UUID()
    /// the scan before the change
    let meta: ProjectMeta
    /// where the files are that were taken out
    let folder: URL
    let removed: [String]
    let added: [String]

    /// There is no way back after this: the files that were taken out are deleted.
    func settle() { try? FileManager.default.removeItem(at: folder) }
}

extension Project {
    /// Takes photos out of the scan, with their files.
    func removePhotos(_ places: [Int], lights: LightPositions?) throws -> PhotoChange {
        let fm = FileManager.default, was = meta, aside = try StagedPhotos.emptyFolder()
        var new = meta
        let names = new.removePhotos(places, lights: lights)
        meta = new
        save()
        for (k, n) in names.enumerated() where fm.fileExists(atPath: framesDir.appendingPathComponent(n).path) {
            do { try fm.moveItem(at: framesDir.appendingPathComponent(n), to: aside.appendingPathComponent(n)) } catch {
                for m in names[..<k] { try? fm.moveItem(at: aside.appendingPathComponent(m), to: framesDir.appendingPathComponent(m)) }
                meta = was
                save()
                throw error
            }
        }
        return PhotoChange(meta: was, folder: aside, removed: names, added: [])
    }

    /// Puts photos in the scan before the one at `place`. With a dome, `firstLED` lit the first of them and the next LEDs
    /// the others; nil: they get no light direction. `found`: their lights from the sphere.
    func addPhotos(_ staged: StagedPhotos, at place: Int, firstLED: Int?, found: [Highlight]?, lights: LightPositions?) throws -> PhotoChange {
        let fm = FileManager.default, was = meta
        let size = try staged.check(width: meta.frames.isEmpty ? 0 : meta.frameWidth, height: meta.frames.isEmpty ? 0 : meta.frameHeight)
        var new = meta
        if new.frames.isEmpty { new.startAgain(width: size.width, height: size.height) }
        let names = new.newNames(staged.photos.map { $0.url.pathExtension })
        var photos: [NewPhoto] = []
        for (k, n) in names.enumerated() {
            var p = NewPhoto(name: n)
            if let firstLED {
                let led = firstLED + k
                if let lights {
                    if led < lights.count {
                        p.led = led
                        p.light = Highlight(x: 0, y: 0, valid: true, dir: lights.directions[led])
                    }
                } else { p.led = led }
            } else if let found, k < found.count { p.light = found[k] }
            photos.append(p)
        }
        new.insertPhotos(photos, at: place, lights: lights)
        for (k, n) in names.enumerated() {
            guard let o = staged.photos[k].original else { continue }
            if new.originalNames == nil { new.originalNames = [:] }
            new.originalNames?[n] = o
        }
        for (k, n) in names.enumerated() {
            let to = framesDir.appendingPathComponent(n)
            do {
                try? fm.removeItem(at: to) // a leftover that the scan doesn't know
                try fm.moveItem(at: staged.photos[k].url, to: to)
            } catch {
                for m in names[..<k] { try? fm.removeItem(at: framesDir.appendingPathComponent(m)) }
                throw error
            }
        }
        meta = new
        save()
        return PhotoChange(meta: was, folder: staged.folder, removed: [], added: names)
    }

    /// Puts the scan back as it was before the change.
    func takeBack(_ c: PhotoChange) throws {
        let fm = FileManager.default
        for n in c.removed {
            let from = c.folder.appendingPathComponent(n)
            if fm.fileExists(atPath: from.path) { try fm.moveItem(at: from, to: framesDir.appendingPathComponent(n)) }
        }
        meta = c.meta
        save()
        for n in c.added { try? fm.removeItem(at: framesDir.appendingPathComponent(n)) }
        c.settle()
    }
}

extension ProjectMeta {
    /// All photos are gone, so the next ones may come from another camera or another place.
    mutating func startAgain(width: Int, height: Int) {
        if width != frameWidth || height != frameHeight {
            sphere = nil
            pallet = nil
        }
        lightsFrom = nil
        highlights = nil
        leds = nil
        ledsGuessed = nil
        originalNames = nil
        setup = nil
        excluded = []
        frameWidth = width
        frameHeight = height
    }
}
