import Foundation

enum Exporter {
    /// Zips a folder with the system's built-in archiver (NSFileCoordinator .forUploading).
    static func zip(_ dir: URL, as name: String) throws -> URL {
        var coordError: NSError?
        var result: Result<URL, Error> = .failure(RelightError.io("Zip failed"))
        NSFileCoordinator().coordinate(readingItemAt: dir, options: [.forUploading], error: &coordError) { zipURL in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).zip")
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.copyItem(at: zipURL, to: dest)
                result = .success(dest)
            } catch {
                result = .failure(error)
            }
        }
        if let coordError { throw coordError }
        return try result.get()
    }

    private static func stage(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func safe(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
    }

    /// relight web format + the OpenLIME viewer page from relight's demo folder.
    static func exportRTI(_ project: Project) throws -> URL {
        let name = safe("\(project.meta.name) RTI")
        let dir = try stage(name)
        let fm = FileManager.default
        for f in try fm.contentsOfDirectory(atPath: project.rtiDir.path) {
            try fm.copyItem(at: project.rtiDir.appendingPathComponent(f), to: dir.appendingPathComponent(f))
        }
        let mm = try RelightInfo.load(from: dir).pixelSizeInMM
        for f in ["normals.png", "albedo.png"] { try scaled(dir.appendingPathComponent(f), mm) }
        for res in ["index.html", "openlime.min.js", "skin.css", "skin.svg"] {
            let parts = res.split(separator: ".", maxSplits: 1).map(String.init)
            if let src = Bundle.main.url(forResource: parts[0], withExtension: parts[1]) {
                try fm.copyItem(at: src, to: dir.appendingPathComponent(res))
            }
        }
        let rti = project.meta.rti
        var notes = ""
        if project.hasAlbedo {
            notes += "albedo.png                the colour of the cloth without light and shadow; its brightness is relative.\n"
        }
        if let c = project.meta.pallet {
            if !c.observed.isEmpty {
                try c.csv.write(to: dir.appendingPathComponent("calibration.csv"), atomically: true, encoding: .utf8)
                notes += "calibration.csv           the 12 patches of the colour card: photo, reference and colour difference (ΔE00).\n"
            }
            notes += String(format: "Scale: %.5f mm per photo pixel, from the 50 mm marks on the calibration pallet.\n", c.mmPerPixel)
            if let from = c.takenFrom { notes += "The pallet was scanned in: \(from)\n" }
        }
        if let ref = rti?.colour { notes += "Colours corrected with: \(ref)\n" }
        let readme = """
        relightCam export — \(project.meta.name)

        info.json + plane_*.jpg   relight web format (type "\(rti?.basis.rawValue ?? "?")", colorspace "rgb"),
                                  \(rti?.width ?? 0)×\(rti?.height ?? 0), fitted from \(rti?.lightsUsed ?? 0) photos.
        normals.png               photometric-stereo normal map (x right, y up, z towards the camera).
        index.html                OpenLIME viewer (from cnr-isti-vclab/relight/demo).
        \(notes)

        Browsers block local files, so serve the folder instead of double-clicking index.html:
            cd "<this folder>" && python3 -m http.server 8000
        then open http://localhost:8000. Any static web host works too.
        """
        try readme.write(to: dir.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        return try zip(dir, as: name)
    }

    /// Writes the real size into a PNG of an export, when it is known.
    private static func scaled(_ url: URL, _ mmPerPixel: Double?) throws {
        guard mmPerPixel != nil, let png = try? Data(contentsOf: url) else { return }
        try PNGScale.add(to: png, mmPerPixel: mmPerPixel).write(to: url)
    }

    /// Albedo and normal map, the pair that CLO 3D, Blender and Unity make a fabric with.
    static func exportTextures(_ project: Project) throws -> URL {
        guard project.hasAlbedo else {
            let what = "an albedo, the colour of the cloth without light and shadow."
            throw RelightError.invalid(project.isImportedRTI ? "This RTI came without \(what)"
                : "This RTI was built before relightCam made \(what) Rebuild the RTI, then save the textures.")
        }
        let name = safe("\(project.meta.name) textures")
        let dir = try stage(name)
        let info = try RelightInfo.load(from: project.rtiDir)
        for f in ["albedo.png", "normals.png"] {
            let to = dir.appendingPathComponent(f)
            try FileManager.default.copyItem(at: project.rtiDir.appendingPathComponent(f), to: to)
            try scaled(to, info.pixelSizeInMM)
        }
        var size = "not known. Set the real size by hand in the other program, or mark the pallet or a ruler in relightCam and rebuild the RTI."
        if let mm = info.pixelSizeInMM, mm > 0 {
            let w: Double = Double(info.width) * mm / 10, h: Double = Double(info.height) * mm / 10
            size = String(format: "%.1f × %.1f cm, %.0f DPI (%.4f mm per pixel). This is stored in both files.", w, h, 25.4 / mm, mm)
        }
        let colour = project.meta.rti?.colour.map { "corrected with: \($0)." } ?? "not calibrated."
        let readme = """
        relightCam textures — \(project.meta.name)

        albedo.png    the colour of the cloth without light and shadow. Use it as texture, colour or base colour.
        normals.png   the relief (x right, y up, z towards the camera: OpenGL). Use it as normal map.
                      If the relief looks inside out, invert its green channel (DirectX).
        Both are \(info.width) × \(info.height) pixels and lie exactly on each other.

        Size:    \(size)
        Colour:  \(colour) The brightness is relative: it depends on the exposure of the photos.
        Limits:  the calculation assumes matt, opaque cloth. Satin, metal thread and lace give errors, and deep grooves stay a bit darker.
                 The picture doesn't repeat without a seam by itself.
        """
        try readme.write(to: dir.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        return try zip(dir, as: name)
    }

    /// Photos + a relight .lp file (light directions), ready for RelightLab / relight-cli on a desktop.
    static func exportCapture(_ project: Project) throws -> URL {
        let name = safe("\(project.meta.name) photos")
        let dir = try stage(name)
        let fm = FileManager.default
        let usable = project.usableIndices
        let indices = usable.isEmpty ? Array(project.meta.frames.indices) : usable
        var lp = "\(indices.count)\n"
        for i in indices {
            let f = project.meta.frames[i]
            let src = project.framesDir.appendingPathComponent(f)
            let dst = dir.appendingPathComponent(f)
            do { try fm.linkItem(at: src, to: dst) } catch { try fm.copyItem(at: src, to: dst) }
            if let d = project.meta.highlights?[i].dir, !usable.isEmpty {
                lp += String(format: "%@ %.6f %.6f %.6f\n", f, d[0], d[1], d[2])
            }
        }
        if !usable.isEmpty {
            try lp.write(to: dir.appendingPathComponent("\(safe(project.meta.name)).lp"), atomically: true, encoding: .utf8)
        }
        return try zip(dir, as: name)
    }
}
