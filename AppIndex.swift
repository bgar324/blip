import AppKit

enum AppFolder: Int {
    case installed, system, nested, utilities
}

struct InstalledApp {
    let url: URL
    let name: String
    let key: [Unicode.Scalar]
    let icon: NSImage
    let folder: AppFolder
    private let wordStarts: Set<Int>

    init(url: URL, name: String, icon: NSImage, folder: AppFolder) {
        self.url = url
        self.name = name
        self.icon = icon
        self.folder = folder
        var letters: [Unicode.Scalar] = []
        var starts = Set<Int>()
        var boundary = false
        for scalar in Self.fold(name).unicodeScalars {
            let isWord = CharacterSet.alphanumerics.contains(scalar)
            if boundary && isWord { starts.insert(letters.count) }
            boundary = !isWord
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) { letters.append(scalar) }
        }
        key = letters
        wordStarts = starts
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    static func searchKey(_ text: String) -> [Unicode.Scalar] {
        fold(text).unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    func rank(_ query: [Unicode.Scalar]) -> (tier: Int, cost: Int)? {
        guard let first = query.first, query.count <= key.count else { return nil }
        let lastStart = key.count - query.count
        var substring: Int?
        var best = Int.max
        for start in 0...lastStart where key[start] == first {
            var cursor = start + 1
            var matched = 1
            while matched < query.count && cursor < key.count {
                if key[cursor] == query[matched] { matched += 1 }
                cursor += 1
            }
            guard matched == query.count else { break }
            let gaps = cursor - start - query.count
            if gaps == 0 {
                if start == 0 { return (query.count == key.count ? 0 : 1, 0) }
                if wordStarts.contains(start) { return (2, 0) }
                if substring == nil { substring = start }
            }
            best = min(best, gaps + start)
        }
        if let substring { return (3, substring) }
        return best == Int.max ? nil : (4, best)
    }
}

// Remember only successful launches, not keystrokes. A short rolling history lets
// newer choices displace old habits and keeps the local store bounded.
final class AppRanking {
    private let defaults: UserDefaults
    private let storageKey = "recentLaunches"
    private var launches: [[String]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        launches = (defaults.array(forKey: storageKey) as? [[String]] ?? []).filter { $0.count == 2 }
    }

    func record(_ url: URL, for query: String) {
        let key = String(String.UnicodeScalarView(InstalledApp.searchKey(query)))
        guard !key.isEmpty else { return }
        launches.insert([key, url.path], at: 0)
        if launches.count > 256 { launches.removeLast(launches.count - 256) }
        defaults.set(launches, forKey: storageKey)
    }

    func results(for text: String, in catalog: [InstalledApp]) -> [InstalledApp] {
        let query = InstalledApp.searchKey(text)
        guard !query.isEmpty else { return [] }
        let key = String(String.UnicodeScalarView(query))
        var counts: [String: Int] = [:]
        for launch in launches.lazy.filter({ $0[0] == key }).prefix(8) {
            counts[launch[1], default: 0] += 1
        }
        // The catalog is already sorted alphabetically. Never let usage or
        // folder priority push a weaker match ahead of a stronger match tier.
        var scores: [(tier: Int, usage: Int, cost: Int, folder: Int, length: Int, index: Int)] = []
        for (index, app) in catalog.enumerated() {
            guard let rank = app.rank(query) else { continue }
            let count = counts.isEmpty ? 0 : counts[app.url.path, default: 0]
            scores.append((rank.tier, -count, rank.cost, app.folder.rawValue, app.key.count, index))
        }
        scores.sort(by: <)
        return scores.prefix(3).map { catalog[$0.index] }
    }
}

final class AppIndex {
    private let queue = DispatchQueue(label: "app.blip.index", qos: .userInitiated)
    private let writableRoots: [URL]
    private let systemRoots: [URL]
    private let update: ([InstalledApp]) -> Void
    private var watches: [URL: DispatchSourceFileSystemObject] = [:]
    private var cached: [URL: (identity: NSObject?, app: InstalledApp)] = [:]
    private var refreshPending = false

    init(
        writableRoots: [URL] = [URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)],
        systemRoots: [URL] = [URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true),
            // macOS hides this link from ordinary directory enumeration.
            URL(fileURLWithPath: "/Applications/Safari.app", isDirectory: true)],
        update: @escaping ([InstalledApp]) -> Void
    ) {
        self.writableRoots = writableRoots
        self.systemRoots = systemRoots
        self.update = update
        queue.async { self.scan() }
    }

    deinit {
        for watch in watches.values { watch.cancel() }
    }

    private func scan() {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .fileResourceIdentifierKey]
        var seen = Set<URL>()
        var watched = Set<URL>()
        var catalog: [InstalledApp] = []
        let ownPath = Bundle.main.bundleURL.standardizedFileURL.path

        func index(_ url: URL, info: URLResourceValues, priority: AppFolder) {
            let target = url.resolvingSymlinksInPath()
            if info.isDirectory != true {
                var directory: ObjCBool = false
                guard info.isSymbolicLink == true,
                      fm.fileExists(atPath: target.path, isDirectory: &directory), directory.boolValue else { return }
            }
            guard target.path != ownPath, seen.insert(target).inserted else { return }
            let identity = info.fileResourceIdentifier as? NSObject
            if let entry = cached[target], entry.identity == identity, entry.app.folder == priority {
                catalog.append(entry.app)
            } else {
                let display = fm.displayName(atPath: url.path)
                let name = display.lowercased().hasSuffix(".app") ? String(display.dropLast(4)) : display
                let app = InstalledApp(url: target, name: name, icon: Self.icon(at: target), folder: priority)
                cached[target] = (identity, app)
                catalog.append(app)
            }
        }

        func visit(_ folder: URL, watch: Bool, priority: AppFolder) {
            if watch && watchDirectory(folder) {
                watched.insert(folder)
            } else if watch && writableRoots.contains(folder) {
                let parent = folder.deletingLastPathComponent()
                if watchDirectory(parent) { watched.insert(parent) }
                if watchDirectory(folder) { watched.insert(folder) }
            }
            guard let contents = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                             options: [.skipsHiddenFiles]) else { return }
            for url in contents {
                guard let info = try? url.resourceValues(forKeys: keys) else { continue }
                if url.pathExtension.lowercased() == "app" {
                    index(url, info: info, priority: priority)
                } else if info.isDirectory == true, info.isPackage != true, info.isSymbolicLink != true {
                    let utility = url.lastPathComponent == "Utilities" || priority == .utilities
                    visit(url, watch: watch, priority: utility ? .utilities : .nested)
                }
            }
        }

        for root in writableRoots { visit(root, watch: true, priority: .installed) }
        for root in systemRoots {
            if root.pathExtension == "app" {
                if let info = try? root.resourceValues(forKeys: keys) { index(root, info: info, priority: .system) }
            } else {
                visit(root, watch: false, priority: .system)
            }
        }
        for url in watches.keys where !watched.contains(url) { watches.removeValue(forKey: url)?.cancel() }
        for url in cached.keys where !seen.contains(url) { cached.removeValue(forKey: url) }
        catalog.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            if order != .orderedSame { return order == .orderedAscending }
            // Prefer the canonical bundle over a differently named alias or game directory.
            func preference(_ app: InstalledApp) -> (Int, Int, String) {
                (app.url.lastPathComponent == app.name + ".app" ? 0 : 1, app.folder.rawValue, app.url.path)
            }
            return preference($0) < preference($1)
        }
        var names = Set<String>()
        let snapshot = catalog.filter { names.insert($0.name.lowercased()).inserted }
        DispatchQueue.main.async { [update] in update(snapshot) }
    }

    private func watchDirectory(_ url: URL) -> Bool {
        if watches[url] != nil { return true }
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY)
        guard fd >= 0 else { return false }
        let invalidated: DispatchSource.FileSystemEvent = [.delete, .rename, .revoke]
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, invalidated], queue: queue)
        watch.setEventHandler { [weak self] in
            guard let self, let watch = self.watches[url] else { return }
            if !watch.data.intersection(invalidated).isEmpty { self.watches.removeValue(forKey: url)?.cancel() }
            guard !self.refreshPending else { return }
            self.refreshPending = true
            self.queue.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self] in
                guard let self else { return }
                self.refreshPending = false
                self.scan()
            }
        }
        watch.setCancelHandler { close(fd) }
        watches[url] = watch
        watch.resume()
        return true
    }

    private static func icon(at url: URL) -> NSImage {
        let source = NSWorkspace.shared.icon(forFile: url.path)
        let bounds = NSRect(x: 0, y: 0, width: 48, height: 48)
        let size = NSSize(width: 24, height: 24)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return source }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        source.draw(in: bounds, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = size
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}
