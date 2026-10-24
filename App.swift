import SwiftUI
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Formate
enum Fmt: String, CaseIterable, Identifiable {
    case pdf = "PDF", jpeg = "JPEG", png = "PNG"
    var id: String { rawValue }
    var ext: String { self == .jpeg ? "jpg" : rawValue.lowercased() }
}

struct ConvError: LocalizedError {
    let msg: String
    var errorDescription: String? { msg }
}

// MARK: - Konvertierung
@discardableResult
func run(_ exe: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
}

func runOut(_ exe: String, _ args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let pipe = Pipe()
    p.standardError = pipe
    p.standardOutput = FileHandle.nullDevice
    do { try p.run() } catch { return "start: \(error)" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}

func officeToPDF(_ src: URL, _ work: URL) throws -> URL {
    let out = work.appendingPathComponent(src.deletingPathExtension().lastPathComponent + ".pdf")
    let candidates = ["/Applications/LibreOffice.app/Contents/MacOS/soffice",
                      "/opt/homebrew/bin/soffice", "/usr/local/bin/soffice"]
    if let soffice = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
        run(soffice, ["--headless", "--convert-to", "pdf", "--outdir", work.path, src.path])
        if FileManager.default.fileExists(atPath: out.path) { return out }
    }
    // Microsoft PowerPoint / Word (sandboxed -> Datei im App-Container austauschen)
    let e = src.pathExtension.lowercased()
    var ms: (app: String, path: String, container: String, doc: String)?
    if ["pptx", "ppt", "pps", "ppsx"].contains(e) {
        ms = ("Microsoft PowerPoint", "/Applications/Microsoft PowerPoint.app", "com.microsoft.Powerpoint", "active presentation")
    } else if ["docx", "doc"].contains(e) {
        ms = ("Microsoft Word", "/Applications/Microsoft Word.app", "com.microsoft.Word", "active document")
    }
    var lastErr = ""
    if let ms = ms, FileManager.default.fileExists(atPath: ms.path) {
        let fm = FileManager.default
        let box = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/\(ms.container)/Data/dc_\(UUID().uuidString.prefix(8))")
        try? fm.createDirectory(at: box, withIntermediateDirectories: true)
        let inCopy = box.appendingPathComponent(src.lastPathComponent)
        let outBox = box.appendingPathComponent("out.pdf")
        try? fm.copyItem(at: src, to: inCopy)
        let saves = [
            "save \(ms.doc) in \"\(outBox.path)\" as save as PDF",
            "save \(ms.doc) in POSIX file \"\(outBox.path)\" as save as PDF",
            "save as \(ms.doc) filename \"\(outBox.path)\" file format save as PDF"
        ]
        for line in saves where !fm.fileExists(atPath: outBox.path) {
            let script = """
            tell application "\(ms.app)"
                open POSIX file "\(inCopy.path)"
                set d to \(ms.doc)
                try
                    \(line)
                on error errMsg
                    close d saving no
                    error errMsg
                end try
                close d saving no
            end tell
            """
            let err = runOut("/usr/bin/osascript", ["-e", script])
            if !fm.fileExists(atPath: outBox.path) && !err.isEmpty { lastErr = err }
        }
        if fm.fileExists(atPath: outBox.path) {
            try? fm.copyItem(at: outBox, to: out)
            try? fm.removeItem(at: box)
            if fm.fileExists(atPath: out.path) { return out }
        }
        try? fm.removeItem(at: box)
    }
    // Fallback: Keynote (kostenlos, öffnet pptx/key)
    if ["pptx", "ppt", "key", "pps", "ppsx"].contains(src.pathExtension.lowercased()),
       FileManager.default.fileExists(atPath: "/Applications/Keynote.app") {
        let s = src.path.replacingOccurrences(of: "\"", with: "\\\"")
        let o = out.path.replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Keynote"
            set d to open POSIX file "\(s)"
            export d to POSIX file "\(o)" as PDF
            close d saving no
        end tell
        """
        run("/usr/bin/osascript", ["-e", script])
        if FileManager.default.fileExists(atPath: out.path) { return out }
    }
    throw ConvError(msg: "Konvertierung fehlgeschlagen.\n" + String(lastErr.prefix(400)))
}

func encode(_ img: NSImage, _ fmt: Fmt) -> Data? {
    guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
    return fmt == .jpeg
        ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        : rep.representation(using: .png, properties: [:])
}

struct Output {
    var files: [URL]
    var zip: URL?
    var thumbs: [NSImage]
}

func makeThumb(_ url: URL) -> NSImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 360,
        kCGImageSourceCreateThumbnailWithTransform: true
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
}

func single(_ u: URL, _ fmt: Fmt) -> Output {
    Output(files: [u], zip: nil, thumbs: fmt == .pdf ? [] : [makeThumb(u)].compactMap { $0 })
}

var pdfCache: [String: URL] = [:]
let pdfCacheLock = NSLock()

// Office -> PDF nur einmal pro Datei (Formatwechsel startet PowerPoint nicht erneut)
func cachedPDF(for src: URL, work: URL) throws -> URL {
    let attrs = try? FileManager.default.attributesOfItem(atPath: src.path)
    let m = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let key = "\(src.path)|\(m)"
    pdfCacheLock.lock(); let hit = pdfCache[key]; pdfCacheLock.unlock()
    if let h = hit, FileManager.default.fileExists(atPath: h.path) { return h }
    let u = try officeToPDF(src, work)
    pdfCacheLock.lock(); pdfCache[key] = u; pdfCacheLock.unlock()
    return u
}

func convert(_ src: URL, to fmt: Fmt) throws -> Output {
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    let base = src.deletingPathExtension().lastPathComponent
    let ext = src.pathExtension.lowercased()
    let imageExts = ["jpg", "jpeg", "png", "heic", "tif", "tiff", "gif", "bmp"]
    let pdfURL: URL

    if ext == "pdf" {
        pdfURL = src
    } else if imageExts.contains(ext) {
        guard let img = NSImage(contentsOf: src) else { throw ConvError(msg: "Bild konnte nicht gelesen werden.") }
        let out = work.appendingPathComponent("\(base).\(fmt.ext)")
        if fmt == .pdf {
            let doc = PDFDocument()
            guard let page = PDFPage(image: img) else { throw ConvError(msg: "PDF-Erstellung fehlgeschlagen.") }
            doc.insert(page, at: 0)
            doc.write(to: out)
        } else {
            guard let d = encode(img, fmt) else { throw ConvError(msg: "Konvertierung fehlgeschlagen.") }
            try d.write(to: out)
        }
        return single(out, fmt)
    } else {
        pdfURL = try cachedPDF(for: src, work: work)
    }

    if fmt == .pdf {
        let out = work.appendingPathComponent("\(base).pdf")
        if !fm.fileExists(atPath: out.path) { try fm.copyItem(at: pdfURL, to: out) }
        return single(out, fmt)
    }

    guard let doc = PDFDocument(url: pdfURL), doc.pageCount > 0 else {
        throw ConvError(msg: "PDF konnte nicht gelesen werden.")
    }
    let imgDir = work.appendingPathComponent(base)
    try fm.createDirectory(at: imgDir, withIntermediateDirectories: true)
    var files: [URL] = []
    for i in 0..<doc.pageCount {
        guard let page = doc.page(at: i) else { continue }
        let b = page.bounds(for: .mediaBox)
        let img = page.thumbnail(of: CGSize(width: b.width * 2, height: b.height * 2), for: .mediaBox)
        guard let d = encode(img, fmt) else { continue }
        let name = doc.pageCount == 1 ? "\(base).\(fmt.ext)" : String(format: "%@_%02d.%@", base, i + 1, fmt.ext)
        let f = imgDir.appendingPathComponent(name)
        try d.write(to: f)
        files.append(f)
    }
    if files.isEmpty { throw ConvError(msg: "Keine Seite konnte konvertiert werden.") }
    if files.count == 1 { return single(files[0], fmt) }
    let zip = work.appendingPathComponent("\(base).zip")
    run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", imgDir.path, zip.path])
    let zipURL: URL? = fm.fileExists(atPath: zip.path) ? zip : nil
    return Output(files: files, zip: zipURL, thumbs: files.prefix(3).compactMap { makeThumb($0) })
}

// MARK: - Mehrere Dateien auf einmal herausziehen
struct FileDragSource: NSViewRepresentable {
    var urls: [URL]
    func makeNSView(context: Context) -> DragNSView { let v = DragNSView(); v.urls = urls; return v }
    func updateNSView(_ v: DragNSView, context: Context) { v.urls = urls }
}

final class DragNSView: NSView, NSDraggingSource {
    var urls: [URL] = []
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard !urls.isEmpty else { return }
        let p = convert(event.locationInWindow, from: nil)
        let items: [NSDraggingItem] = urls.enumerated().map { (i, u) in
            let item = NSDraggingItem(pasteboardWriter: u as NSURL)
            let d = CGFloat(min(i, 6)) * 3
            item.setDraggingFrame(NSRect(x: p.x - 28 + d, y: p.y - 28 - d, width: 56, height: 56),
                                  contents: NSWorkspace.shared.icon(forFile: u.path))
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

// MARK: - Mauszeiger-Tracking
struct MouseTracker: NSViewRepresentable {
    @Binding var look: CGSize
    func makeNSView(context: Context) -> TrackerView {
        let v = TrackerView(); let b = $look; v.onMove = { b.wrappedValue = $0 }; return v
    }
    func updateNSView(_ v: TrackerView, context: Context) {
        let b = $look; v.onMove = { b.wrappedValue = $0 }
    }
}

final class TrackerView: NSView {
    var onMove: ((CGSize) -> Void)?
    private var timer: Timer?
    private var last = CGSize.zero
    override func viewDidMoveToWindow() {
        timer?.invalidate()
        guard window != nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private func tick() {
        guard let w = window else { return }
        let m = w.mouseLocationOutsideOfEventStream
        let c = convert(NSPoint(x: bounds.midX, y: bounds.midY + 22), to: nil)
        let dx = max(-1, min(1, (m.x - c.x) / 350))
        let dy = max(-1, min(1, (c.y - m.y) / 250))
        let n = CGSize(width: dx, height: dy)
        if abs(n.width - last.width) > 0.004 || abs(n.height - last.height) > 0.004 {
            last = n
            onMove?(n)
        }
    }
}

// MARK: - Figur
enum Mood { case idle, busy, done, error }

struct HairShape: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h * 0.85))
        p.addQuadCurve(to: CGPoint(x: w * 0.5, y: 0), control: CGPoint(x: -w * 0.02, y: h * 0.05))
        p.addQuadCurve(to: CGPoint(x: w, y: h * 0.85), control: CGPoint(x: w * 1.02, y: h * 0.05))
        p.addQuadCurve(to: CGPoint(x: w * 0.78, y: h * 0.55), control: CGPoint(x: w * 0.96, y: h * 0.62))
        p.addQuadCurve(to: CGPoint(x: w * 0.22, y: h * 0.55), control: CGPoint(x: w * 0.5, y: h * 0.32))
        p.addQuadCurve(to: CGPoint(x: 0, y: h * 0.85), control: CGPoint(x: w * 0.04, y: h * 0.62))
        p.closeSubpath()
        return p
    }
}

struct SmileShape: Shape {
    var bend: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: r.width, y: 0), control: CGPoint(x: r.width / 2, y: bend))
        return p
    }
}

struct HalfMoon: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: r.width, y: 0), control: CGPoint(x: r.width / 2, y: r.height * 2))
        p.closeSubpath()
        return p
    }
}

struct Shoulders: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h))
        p.addLine(to: CGPoint(x: 0, y: h * 0.6))
        p.addQuadCurve(to: CGPoint(x: w * 0.5, y: 0), control: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: w, y: h * 0.6), control: CGPoint(x: w, y: 0))
        p.addLine(to: CGPoint(x: w, y: h))
        p.closeSubpath()
        return p
    }
}

struct PointingArm: View {
    let skin: Color
    let sleeve: Color
    let trim: Color
    @State private var wiggle = false
    var body: some View {
        HStack(spacing: -4) {
            Capsule().fill(sleeve).frame(width: 64, height: 28)
                .overlay(alignment: .trailing) {
                    RoundedRectangle(cornerRadius: 6).fill(trim).frame(width: 14, height: 28)
                }
                .overlay(Capsule().stroke(trim.opacity(0.55), lineWidth: 1.5))
            ZStack(alignment: .leading) {
                Capsule().fill(skin).frame(width: 38, height: 11).offset(x: 10, y: -4)
                Circle().fill(skin).frame(width: 26, height: 26)
            }
        }
        .rotationEffect(.degrees(-10), anchor: .leading)
        .offset(x: 83 + (wiggle ? 7 : 0), y: 36)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { wiggle = true }
        }
    }
}

struct MemojiView: View {
    var look: CGSize
    var mood: Mood
    @State private var blink = false

    private let skin = Color(red: 0.87, green: 0.65, blue: 0.49)
    private let skinDark = Color(red: 0.75, green: 0.52, blue: 0.38)
    private let hair = Color(red: 0.24, green: 0.15, blue: 0.11)
    // Kleidungsfarben (hier anpassen)
    private let sweater = Color(red: 0.72, green: 0.72, blue: 0.73)
    private let trim = Color(red: 0.10, green: 0.10, blue: 0.11)
    private let frameGray = Color(white: 0.42)
    private let mouthFill = Color(red: 0.45, green: 0.13, blue: 0.16)

    var body: some View {
        ZStack {
            // Hals + Oberkörper
            Rectangle().fill(skinDark).frame(width: 30, height: 30).offset(y: 40)
            Shoulders().fill(sweater)
                .overlay(Shoulders().stroke(trim.opacity(0.55), lineWidth: 1.5))
                .frame(width: 140, height: 92).offset(y: 69)
            Capsule().fill(trim).frame(width: 56, height: 12).offset(y: 66)

            // Zeigender Arm
            PointingArm(skin: skin, sleeve: sweater, trim: trim)
                .opacity(mood == .done ? 1 : 0)
                .offset(x: mood == .done ? 0 : -50)
                .animation(.spring(response: 0.5, dampingFraction: 0.6), value: mood)

            head
        }
        .frame(width: 170, height: 230)
        .onReceive(Timer.publish(every: 3.4, on: .main, in: .common).autoconnect()) { _ in
            blink = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { blink = false }
        }
    }

    var head: some View {
        ZStack {
            ForEach([CGFloat(-1), CGFloat(1)], id: \.self) { s in
                Circle().fill(skin).frame(width: 22, height: 22).offset(x: s * 49, y: 6)
            }
            Ellipse().fill(skin).frame(width: 98, height: 110)
            ZStack {
                HairShape().fill(hair).frame(width: 104, height: 62).offset(y: -2)
            }
            .offset(x: look.width * 3, y: -26)
            features.offset(x: look.width * 7, y: look.height * 4)
        }
        .frame(width: 120, height: 124)
        .rotation3DEffect(.degrees(Double(look.width) * 22), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(Double(look.height) * 12), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .rotationEffect(.degrees(Double(look.width) * 4))
        .offset(x: look.width * 9, y: -22 + look.height * 5)
        .animation(.easeOut(duration: 0.14), value: look)
    }

    var features: some View {
        ZStack {
            ForEach([CGFloat(-1), CGFloat(1)], id: \.self) { s in
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.12)).frame(width: 36, height: 30)
                    Ellipse().fill(Color.white).frame(width: 17, height: blink ? 2 : 18)
                    Circle().fill(Color(white: 0.12)).frame(width: 9, height: 9)
                        .offset(x: look.width * 4, y: look.height * 4)
                        .opacity(blink ? 0 : 1)
                    RoundedRectangle(cornerRadius: 12).stroke(frameGray, lineWidth: 3).frame(width: 36, height: 30)
                }
                .offset(x: s * 23, y: -2)
                Capsule().fill(hair).frame(width: 20, height: 4.5)
                    .rotationEffect(.degrees(Double(s) * -6))
                    .offset(x: s * 23, y: mood == .done ? -25 : -21)
            }
            Rectangle().fill(frameGray).frame(width: 8, height: 3).offset(y: -4)
            Capsule().fill(skinDark).frame(width: 9, height: 5).offset(y: 16)
            mouth.offset(y: 34)
        }
    }

    @ViewBuilder var mouth: some View {
        switch mood {
        case .idle:
            SmileShape(bend: 18).stroke(mouthFill, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 30, height: 12)
        case .busy:
            Ellipse().fill(mouthFill).frame(width: 11, height: 13)
        case .done:
            HalfMoon().fill(mouthFill).frame(width: 36, height: 20)
        case .error:
            SmileShape(bend: -14).stroke(mouthFill, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 26, height: 10).offset(y: 8)
        }
    }
}

// MARK: - Look
let ink = Color(red: 0.09, green: 0.09, blue: 0.10)
let paper = Color(red: 0.96, green: 0.95, blue: 0.91)
let board = Color(red: 0.89, green: 0.87, blue: 0.82)
let signal = Color(red: 0.20, green: 0.33, blue: 1.0)

struct Tail: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: r.width, y: 0))
        p.addLine(to: CGPoint(x: r.width / 2, y: r.height))
        p.closeSubpath()
        return p
    }
}

func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .monospaced)
}

// MARK: - UI
struct ContentView: View {
    @State private var source: URL?
    @State private var output: Output?
    @State private var zipMode = false
    @State private var fmt: Fmt = .pdf
    @State private var busy = false
    @State private var error: String?
    @State private var targeted = false
    @State private var token = UUID()
    @State private var look: CGSize = .zero

    var multi: Bool { (output?.files.count ?? 0) > 1 }
    var shown: [URL] {
        guard let o = output else { return [] }
        if zipMode, let z = o.zip { return [z] }
        return o.files
    }
    var mood: Mood { busy ? .busy : (error != nil ? .error : (output != nil ? .done : .idle)) }
    var bubble: String {
        switch mood {
        case .idle: return source == nil ? "Datei reinziehen." : "Format wählen."
        case .busy: return "Moment …"
        case .done:
            if multi && !zipMode { return "\(output?.files.count ?? 0) Seiten. Fertig." }
            return "Fertig. Da, nimm."
        case .error: return "Das ging schief."
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            dropPanel
            centerColumn
            resultPanel
        }
        .padding(22)
        .frame(minWidth: 880, minHeight: 450)
        .background(board)
        .preferredColorScheme(.light)
        .onAppear {
            if let u = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
               let img = NSImage(contentsOf: u) {
                NSApplication.shared.applicationIconImage = img
            }
        }
    }

    // Karte mit harter Kante statt weichem Schatten
    func card(fill: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(ink).offset(x: 5, y: 5)
            RoundedRectangle(cornerRadius: 6).fill(fill)
            RoundedRectangle(cornerRadius: 6).stroke(ink, lineWidth: 2)
        }
    }

    func header(_ n: String, _ title: String, fg: Color, bg: Color) -> some View {
        HStack(spacing: 8) {
            Text(n).font(mono(11, .bold)).foregroundColor(bg)
                .padding(.horizontal, 5).padding(.vertical, 2).background(fg)
            Text(title).font(mono(11, .semibold)).tracking(2).foregroundColor(fg)
            Spacer()
        }
    }

    var centerColumn: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Text(bubble)
                .font(mono(11, .semibold)).foregroundColor(ink)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Rectangle().fill(paper))
                .overlay(Rectangle().stroke(ink, lineWidth: 2))
            Tail().fill(ink).frame(width: 12, height: 7)
            MemojiView(look: look, mood: mood)
                .background(MouseTracker(look: $look))
            Rectangle().fill(ink).frame(height: 2)
        }
        .frame(width: 170)
        .padding(.bottom, 5)
        .zIndex(1)
    }

    var dropPanel: some View {
        VStack(spacing: 0) {
            header("01", "DATEI", fg: ink, bg: paper)
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: source == nil ? "tray.and.arrow.down" : "doc")
                    .font(.system(size: 38, weight: .light)).foregroundColor(ink)
                Text(source?.lastPathComponent ?? "Hier ablegen")
                    .font(mono(13, source == nil ? .regular : .semibold))
                    .foregroundColor(ink)
                    .multilineTextAlignment(.center).lineLimit(2)
            }
            Spacer()
            HStack(spacing: 6) {
                Text("ALS").font(mono(11, .semibold)).tracking(2).foregroundColor(ink).padding(.trailing, 4)
                ForEach(Fmt.allCases) { f in
                    Button { fmt = f; start() } label: {
                        Text(f.rawValue).font(mono(12, .bold))
                            .foregroundColor(fmt == f ? paper : ink)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Rectangle().fill(fmt == f ? ink : Color.clear))
                            .overlay(Rectangle().stroke(ink, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(card(fill: targeted ? Color(red: 0.84, green: 0.88, blue: 1.0) : paper))
        .overlay(
            RoundedRectangle(cornerRadius: 3).strokeBorder(ink.opacity(source == nil ? 0.35 : 0),
                                                           style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .padding(8)
        )
        .padding(.trailing, 5).padding(.bottom, 5)
        .offset(y: targeted ? -2 : 0)
        .animation(.easeOut(duration: 0.12), value: targeted)
        .onDrop(of: [.fileURL], isTargeted: $targeted, perform: handleDrop)
    }

    @ViewBuilder var resultArt: some View {
        if let o = output {
            if multi && !zipMode && !o.thumbs.isEmpty {
                ZStack {
                    ForEach(Array(o.thumbs.enumerated().reversed()), id: \.offset) { item in
                        Image(nsImage: item.element)
                            .resizable().scaledToFit().frame(height: 92)
                            .border(ink, width: 2)
                            .rotationEffect(.degrees(Double(item.offset) * 6 - 6))
                            .offset(x: CGFloat(item.offset) * 12 - 12, y: CGFloat(-item.offset) * 3)
                    }
                }
                .frame(height: 112)
                Text("\(o.files.count) BILDER")
                    .font(mono(13, .bold)).tracking(2).foregroundColor(paper)
                Text(o.files[0].deletingLastPathComponent().lastPathComponent)
                    .font(mono(11)).foregroundColor(paper.opacity(0.8)).lineLimit(1)
            } else {
                let u = shown.first ?? o.files[0]
                if !zipMode, let t = o.thumbs.first {
                    Image(nsImage: t).resizable().scaledToFit().frame(height: 84)
                        .border(ink, width: 2).rotationEffect(.degrees(-3))
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: u.path))
                        .resizable().frame(width: 76, height: 76)
                        .rotationEffect(.degrees(-4))
                        .shadow(color: .black.opacity(0.35), radius: 0, x: 4, y: 4)
                }
                Text(u.lastPathComponent)
                    .font(mono(13, .semibold)).foregroundColor(paper)
                    .multilineTextAlignment(.center).lineLimit(2)
            }
        }
    }

    var resultPanel: some View {
        let done = output != nil
        let fg = done ? paper : ink
        return VStack(spacing: 0) {
            header("02", "ERGEBNIS", fg: fg, bg: done ? signal : paper)
            ZStack {
                VStack(spacing: 12) {
                    Spacer()
                    if busy {
                        ProgressView().progressViewStyle(.linear).tint(ink).frame(width: 150)
                        Text("konvertiere").font(mono(12)).foregroundColor(ink)
                    } else if done {
                        resultArt
                    } else if let e = error {
                        Text("FEHLER").font(mono(12, .bold)).tracking(2).foregroundColor(ink)
                        Text(e).font(mono(11)).foregroundColor(ink)
                            .multilineTextAlignment(.center).lineLimit(6)
                    } else {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 38, weight: .light)).foregroundColor(ink.opacity(0.35))
                        Text("noch nichts").font(mono(13)).foregroundColor(ink.opacity(0.45))
                    }
                    Spacer()
                }
                if done { FileDragSource(urls: shown) }
            }
            HStack {
                Text(done ? (multi && !zipMode ? "ALLE RAUSZIEHEN ↗" : "RAUSZIEHEN ↗") : " ")
                    .font(mono(11, .semibold)).tracking(2).foregroundColor(paper)
                Spacer()
                if multi && output?.zip != nil {
                    Button { zipMode.toggle() } label: {
                        Text(zipMode ? "ZIP ↔" : "EINZELN ↔")
                            .font(mono(11, .bold)).foregroundColor(paper)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .overlay(Rectangle().stroke(paper, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(card(fill: done ? signal : paper))
        .padding(.trailing, 5).padding(.bottom, 5)
        .animation(.easeOut(duration: 0.15), value: done)
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let p = providers.first else { return false }
        p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var url: URL?
            if let d = item as? Data { url = URL(dataRepresentation: d, relativeTo: nil) }
            else if let u = item as? URL { url = u }
            if let url { DispatchQueue.main.async { source = url; start() } }
        }
        return true
    }

    func start() {
        guard let src = source else { return }
        let t = UUID(); token = t
        busy = true; output = nil; error = nil
        let f = fmt
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try convert(src, to: f) }
            DispatchQueue.main.async {
                guard token == t else { return }
                busy = false
                switch r {
                case .success(let o): output = o
                case .failure(let e): error = e.localizedDescription
                }
            }
        }
    }
}

@main
struct DropConvertApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
            .windowResizability(.contentMinSize)
    }
}
