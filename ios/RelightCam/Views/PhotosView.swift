import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// The photos of a scan as a contact sheet: look at one under its own light, leave photos out, delete them, and add
/// photos at any place. Works like the same page on the website.
struct FramesView: View {
    @Bindable var project: Project

    /// where new photos go: before the photo at `place`. `led`: the open place that was tapped
    struct Spot {
        var place = 0
        var led: Int?
    }
    /// a photo, or an open place
    struct Tile: Identifiable {
        let id: String
        var photo: Int?
        var spot = Spot()
        var title = ""
    }
    /// which LED lit the new photos
    struct Question: Identifiable {
        let id = UUID()
        let staged: StagedPhotos
        let place: Int
        let start: Int
    }

    /// the photo that is shown large
    @State private var at = 0
    /// places, while choosing several photos
    @State private var chosen: Set<Int>?
    /// the light file that the lights of this scan came from
    @State private var lights: LightPositions?
    @State private var spot = Spot()
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var items: [PhotosPickerItem] = []
    @State private var question: Question?
    /// photos that go again when the question stays without an answer
    @State private var waiting: StagedPhotos?
    @State private var busy: String?
    @State private var errorText: String?
    /// what just happened, with the way back
    @State private var change: PhotoChange?
    @State private var note = ""

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 16, alignment: .top)]

    private var count: Int { project.meta.frames.count }
    private var lit: Bool { project.lightsAreCurrent && count > 0 }
    private var total: Int { lights?.count ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            if count > 0 { look }
            Hairline()
            contact
        }
        .background(Look.page)
        .navigationTitle("Photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Look.page, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(chosen == nil ? "Select" : "Done") { chosen = chosen == nil ? [] : nil }.disabled(count == 0)
            }
        }
        .overlay(alignment: .bottom) { if change != nil { undoBar } }
        .overlay { if let busy { BusyBox(busy) } }
        .allowsHitTesting(busy == nil)
        .photosPicker(isPresented: $showPhotoPicker, selection: $items, maxSelectionCount: nil, selectionBehavior: .ordered, matching: .images)
        .onChange(of: items) { _, picked in
            guard !picked.isEmpty else { return }
            Task { await take(picked); items = [] }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await take(urls) }
            case .failure(let e): errorText = e.localizedDescription
            }
        }
        .sheet(item: $question, onDismiss: { waiting?.discard(); waiting = nil }) { q in
            LEDQuestion(count: q.staged.photos.count, directions: lights?.directions ?? [], taken: taken, led: q.start) { led in
                waiting = nil
                Task { await add(q.staged, at: q.place, firstLED: led) }
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
        .task(id: change?.id) {
            guard change != nil else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { settle() }
        }
        .onAppear { prepare() }
        .onDisappear { settle() }
    }

    // MARK: the photo that is chosen

    private var look: some View {
        let m = project.meta, ratio = m.frameHeight > 0 ? CGFloat(m.frameWidth) / CGFloat(m.frameHeight) : 4 / 3
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                FrameThumb(url: m.frames.indices.contains(at) ? project.frameURLs[at] : nil, maxPixel: 1200)
                    .aspectRatio(ratio, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 190)
                if lit { plan.frame(width: 144, height: 144) }
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.inter(.subheadline, .semibold)).foregroundStyle(Look.ink)
                    Text(subtitle).font(.inter(.caption)).foregroundStyle(Look.dim)
                }
                .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                if lit {
                    Button(allOut ? "Use" : "Leave out") { leaveOut(picked, !allOut) }
                        .buttonStyle(.boxSmall).disabled(picked.isEmpty)
                }
                Button { remove(picked) } label: { Label("Delete", systemImage: "trash") }
                    .buttonStyle(.boxSmall).disabled(picked.isEmpty)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 12)
    }

    /// the lights from above; drag over it to see the photo of each LED
    private var plan: some View {
        LightPlan(directions: project.lightDirections, grey: Set(project.meta.excluded), highlight: chosen == nil ? at : nil)
            .overlay {
                GeometryReader { geo in
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                            guard chosen == nil else { return }
                            if let i = LightPlan.Layout(project.lightDirections, in: geo.size).nearest(to: v.location), i != at { at = i }
                        })
                }
            }
    }

    /// places that the buttons work on
    private var picked: [Int] {
        if let chosen { return chosen.sorted() }
        return project.meta.frames.indices.contains(at) ? [at] : []
    }

    private var allOut: Bool {
        let out = Set(project.meta.excluded)
        return !picked.isEmpty && picked.allSatisfy { out.contains($0) }
    }

    private var title: String {
        guard let chosen else { return "Photo \(at + 1) of \(count)" }
        return chosen.isEmpty ? "Tap the photos" : "\(Self.many(chosen.count)) selected"
    }

    private var subtitle: String {
        guard chosen == nil, project.meta.frames.indices.contains(at) else { return "of \(count)" }
        var parts: [String] = []
        let label = project.photoLabel(at)
        if label.hasPrefix("LED") { parts.append(label) }
        if project.meta.excluded.contains(at) { parts.append("left out of the RTI") } else if noLight(at) { parts.append("no light direction") }
        if parts.isEmpty { parts.append(project.meta.originalNames?[project.meta.frames[at]] ?? project.meta.frames[at]) }
        return parts.joined(separator: ", ")
    }

    private func noLight(_ i: Int) -> Bool {
        guard lit, let hs = project.meta.highlights, hs.indices.contains(i) else { return false }
        return !hs[i].valid
    }

    private static func many(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n) photos" }

    // MARK: the sheet

    private var contact: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if count == 0 {
                        Text("This scan has no photos. Add photos to go on with it.").hint()
                    } else {
                        Text("Tap a photo to see it with its light. Tap the + beside it to add photos at that spot.").hint()
                    }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(tiles) { t in
                            if let i = t.photo {
                                if project.meta.frames.indices.contains(i) { photo(i).zIndex(i == at ? 1 : 0) }
                            } else { openPlace(t) }
                        }
                    }
                }
                .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 90)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: at) { _, i in
                guard project.meta.frames.indices.contains(i) else { return }
                withAnimation { proxy.scrollTo(project.meta.frames[i]) }
            }
        }
    }

    /// The photos in order, with a place to fill where an LED has no photo.
    private var tiles: [Tile] {
        let m = project.meta, open = lit && m.lightsFrom != nil
        var out: [Tile] = []
        func gap(_ place: Int) {
            guard open, place == 0 || m.leds?[m.frames[place - 1]] != nil else { return }
            let free = m.freeLeds(at: place, total: total)
            guard let first = free.first, let last = free.last else { return }
            if free.count > 4 {
                out.append(Tile(id: "open \(first)", spot: Spot(place: place, led: first), title: "LED \(first + 1) to \(last + 1)"))
            } else {
                for n in free { out.append(Tile(id: "open \(n)", spot: Spot(place: place, led: n), title: "LED \(n + 1)")) }
            }
        }
        for i in m.frames.indices {
            gap(i)
            out.append(Tile(id: m.frames[i], photo: i))
        }
        gap(m.frames.count)
        out.append(Tile(id: "add", spot: Spot(place: m.frames.count), title: "Add photos"))
        return out
    }

    private func photo(_ i: Int) -> some View {
        let out = project.meta.excluded.contains(i), bad = noLight(i)
        let on = chosen?.contains(i) ?? (i == at)
        let label = project.photoLabel(i)
        return VStack(alignment: .leading, spacing: 4) {
            Button { tap(i) } label: {
                FrameThumb(url: project.frameURLs[i]).aspectRatio(4 / 3, contentMode: .fit)
                    .opacity(out ? 0.35 : 1)
                    .overlay { if out { Cross().stroke(Look.red, lineWidth: 1.5) } }
                    .overlay { if on { RoundedRectangle(cornerRadius: 6).strokeBorder(Look.blue, lineWidth: 3) } }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .leading) {
                if on && chosen == nil { plus(i, "Add photos before this one").offset(x: -30) }
            }
            .overlay(alignment: .trailing) {
                if on && chosen == nil { plus(i + 1, "Add photos after this one").offset(x: 30) }
            }
            .accessibilityLabel("Photo \(label)" + (out ? ", left out" : bad ? ", no light direction" : ""))
            .accessibilityAddTraits(on ? [.isSelected] : [])
            HStack(spacing: 4) {
                Text(label).monospacedDigit()
                if bad && !out { Image(systemName: "exclamationmark.triangle").foregroundStyle(Look.red) }
            }
            .font(.inter(.caption)).foregroundStyle(on ? Look.blue : Look.dim)
            .accessibilityHidden(true)
        }
    }

    private func plus(_ place: Int, _ name: String) -> some View {
        addMenu(Spot(place: place)) {
            Image(systemName: "plus").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .frame(width: 26, height: 26).background(Look.blue, in: Circle())
                .overlay { Circle().strokeBorder(Look.page, lineWidth: 2).padding(-2) }
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(name)
    }

    private func openPlace(_ t: Tile) -> some View {
        addMenu(t.spot) {
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Look.blue, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay { Image(systemName: "plus").font(.system(size: 18, weight: .light)).foregroundStyle(Look.blue) }
                Text(t.title).font(.inter(.caption)).foregroundStyle(Look.dim)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(t.spot.led == nil ? "Add photos at the end" : "Add the photo of \(t.title)")
    }

    private func addMenu<L: View>(_ to: Spot, @ViewBuilder label: () -> L) -> some View {
        Menu {
            Button { spot = to; showPhotoPicker = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
            Button { spot = to; showFileImporter = true } label: { Label("From Files", systemImage: "folder") }
        } label: { label() }
    }

    private var undoBar: some View {
        HStack(spacing: 14) {
            Text(note).font(.inter(.subheadline)).foregroundStyle(Look.ink)
            Button("Undo") { undo() }.font(.inter(.subheadline, .semibold)).foregroundStyle(Look.ray)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .toolPanel()
        .padding(.horizontal, 20).padding(.bottom, 14)
    }

    // MARK: changes

    private func prepare() {
        lights = lightFile()
        let had = project.meta.leds
        project.meta.keepLeds(lights)
        if project.meta.leds != had { project.save() }
        at = min(at, max(0, count - 1))
    }

    private func tap(_ i: Int) {
        if chosen == nil { at = i } else if chosen?.remove(i) == nil { chosen?.insert(i) }
    }

    private func leaveOut(_ list: [Int], _ out: Bool) {
        settle()
        project.meta.rememberRTI()
        var all = Set(project.meta.excluded)
        if out { all.formUnion(list) } else { all.subtract(list) }
        project.meta.excluded = all.sorted()
        project.save()
    }

    private func remove(_ list: [Int]) {
        guard let first = list.first else { return }
        settle()
        do {
            change = try project.removePhotos(list, lights: lights)
            note = "\(Self.many(list.count)) deleted."
            chosen = nil
            at = min(first, max(0, count - 1))
        } catch { errorText = error.localizedDescription }
    }

    private func undo() {
        guard let c = change else { return }
        change = nil
        do { try project.takeBack(c) } catch { errorText = error.localizedDescription }
        FrameThumb.forget()
        chosen = nil
        at = min(at, max(0, count - 1))
    }

    /// The last change stays: its files go.
    private func settle() {
        change?.settle()
        change = nil
    }

    // MARK: adding

    private func take(_ picked: [PhotosPickerItem]) async {
        busy = "Reading \(Self.many(picked.count))…"
        defer { busy = nil }
        guard var s = try? StagedPhotos() else { return }
        for (i, item) in picked.enumerated() {
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let url = s.folder.appendingPathComponent("\(i).\(ext)")
            guard let data = try? await item.loadTransferable(type: Data.self), (try? data.write(to: url)) != nil else {
                s.discard()
                errorText = "Photo \(i + 1) can't be read. Nothing was added."
                return
            }
            s.photos.append(StagedPhotos.Photo(url: url, original: nil))
        }
        await place(s)
    }

    private func take(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        busy = "Reading \(Self.many(urls.count))…"
        defer { busy = nil }
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let result: Result<StagedPhotos, Error> = await Task.detached { () -> Result<StagedPhotos, Error> in
            Result {
                var s = try StagedPhotos()
                for (i, u) in sorted.enumerated() {
                    let ok = u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    let to = s.folder.appendingPathComponent("\(i).\(u.pathExtension.isEmpty ? "jpg" : u.pathExtension)")
                    do { try FileManager.default.copyItem(at: u, to: to) } catch { s.discard(); throw error }
                    s.photos.append(StagedPhotos.Photo(url: to, original: u.lastPathComponent))
                }
                return s
            }
        }.value
        switch result {
        case .success(let s): await place(s)
        case .failure(let e): errorText = e.localizedDescription
        }
    }

    /// Adds the photos, or asks first which LED lit them.
    private func place(_ s: StagedPhotos) async {
        let m = project.meta, to = min(spot.place, count)
        do { _ = try s.check(width: count == 0 ? 0 : m.frameWidth, height: count == 0 ? 0 : m.frameHeight) } catch {
            s.discard()
            errorText = error.localizedDescription
            return
        }
        guard lit, m.lightsFrom != nil else { await add(s, at: to, firstLED: nil); return }
        if let first = m.firstLED(for: s.photos.count, at: to, led: spot.led, total: total) {
            await add(s, at: to, firstLED: first)
        } else {
            let near = to > 0 ? m.leds?[m.frames[to - 1]] : nil
            waiting = s
            question = Question(staged: s, place: to, start: spot.led ?? m.freeLeds(at: to, total: total).first ?? near ?? 0)
        }
    }

    private func add(_ s: StagedPhotos, at place: Int, firstLED: Int?) async {
        var found: [Highlight]?, more = ""
        if lit, project.meta.lightsFrom == nil, let sphere = project.meta.sphere {
            busy = "Finding highlights…"
            let urls = s.photos.map { $0.url }, w = project.meta.frameWidth, h = project.meta.frameHeight
            let hs = await Task.detached(priority: .userInitiated) {
                LightDetector.detectAll(frames: urls, sphere: sphere, frameWidth: w, frameHeight: h)
            }.value
            found = hs
            busy = nil
            let without = hs.filter { !$0.valid }.count
            if without > 0 { more = " No highlight found in \(without)." }
        }
        settle()
        do {
            let c = try project.addPhotos(s, at: place, firstLED: firstLED, found: found, lights: lights)
            FrameThumb.forget()
            change = c
            note = "\(Self.many(c.added.count)) added." + more
            chosen = nil
            at = place
        } catch {
            s.discard()
            errorText = error.localizedDescription
        }
    }

    /// LEDs that have a photo
    private var taken: Set<Int> { Set(project.meta.frames.compactMap { project.meta.leds?[$0] }) }

    /// The light file that the lights of this scan came from: its own copy, that of the dome, or the built-in one.
    private func lightFile() -> LightPositions? {
        guard let name = project.meta.lightsFrom, let hs = project.meta.highlights else { return nil }
        var files: [LightPositions] = []
        if let text = try? String(contentsOf: project.lightFileURL, encoding: .utf8), let own = try? LightPositions.parse(text, name: name) { files.append(own) }
        if let dome = DomeMIDI.shared.lights { files.append(dome) }
        if let ua = ProjectView.uaDomeLights { files.append(ua) }
        return files.first { $0.covers(hs) }
    }
}

/// Which LED lit the first of the new photos?
struct LEDQuestion: View {
    let count: Int
    let directions: [[Double]]
    let taken: Set<Int>
    @State var led: Int
    /// nil: add them without a light direction
    let answer: (Int?) -> Void
    @Environment(\.dismiss) private var dismiss

    private var last: Int { (directions.isEmpty ? DomeMIDI.maxLEDs : directions.count) - 1 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHead(over: "Add photos", title: count == 1 ? "Which LED lit this photo?" : "Which LED lit the first photo?")
                if !directions.isEmpty {
                    GeometryReader { geo in
                        LightPlan(directions: directions, grey: taken, highlight: led)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                                if let i = LightPlan.Layout(directions, in: geo.size).nearest(to: v.location) { led = i }
                            })
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 320).frame(maxWidth: .infinity)
                }
                Stepper("LED \(led + 1)", value: $led, in: 0...max(0, last)).font(.inter(.body, .semibold)).monospacedDigit()
                Text(hint).hint()
                if count > 1 && led + count - 1 > last { Warning("Photos past the last LED get no direction.") }
                HStack(spacing: 10) {
                    Button(count == 1 ? "Add photo" : "Add photos") { answer(led); dismiss() }.buttonStyle(.boxMain)
                    Button("Add without direction") { answer(nil); dismiss() }.buttonStyle(.box)
                }
            }
            .padding(20)
        }
        .background(Look.page)
        .onAppear { led = min(max(0, led), max(0, last)) }
    }

    private var hint: String {
        if count > 1 { return "The next ones follow: LED \(led + 2)" + (count > 2 ? " to \(led + count)." : ".") }
        if taken.contains(led) { return "This LED has a photo already. Leave out or delete the one you don't want." }
        return directions.isEmpty ? "Choose its number." : "Point at the LED on the plan, or choose its number."
    }
}

/// Two diagonals: this photo is left out.
struct Cross: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        }
    }
}
