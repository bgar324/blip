import AppKit

private final class QuitProbe: NSObject, NSApplicationDelegate {
    var requested = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        requested = true
        return .terminateCancel
    }
}

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

private func spin(until ready: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: 4)
    while !ready() && Date() < deadline {
        if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }
    return ready()
}

private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for child in view.subviews {
        if let match = find(type, in: child) { return match }
    }
    return nil
}

private func key(_ characters: String, code: UInt16, window: NSWindow, modifiers: NSEvent.ModifierFlags = []) {
    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else {
        fatalError("Could not construct key event")
    }
    NSApp.sendEvent(event)
}

private func screenshot(_ window: NSWindow, at url: URL) throws {
    let view = window.contentView!
    view.layoutSubtreeIfNeeded()
    window.display()
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

private func fixture(_ name: String, in folder: URL, marker: URL) throws -> URL {
    let app = folder.appendingPathComponent(name + ".app")
    let macOS = app.appendingPathComponent("Contents/MacOS")
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    let plist: [String: Any] = [
        "CFBundleExecutable": "Fixture", "CFBundleName": name, "CFBundlePackageType": "APPL",
        "CFBundleIdentifier": "app.blip.smoke." + name.filter { $0.isLetter }.lowercased(), "LSUIElement": true
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: app.appendingPathComponent("Contents/Info.plist"))
    let executable = macOS.appendingPathComponent("Fixture")
    let escapedPath = marker.path.replacingOccurrences(of: "'", with: "'\\''")
    try "#!/bin/sh\nprintf '%s' '\(name)' > '\(escapedPath)'\n".write(to: executable, atomically: false, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    return app
}

func runSmoke() {
    do {
        let stage = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let folder = stage.appendingPathComponent("fixture-apps", isDirectory: true)
        let nested = folder.appendingPathComponent("Tools", isDirectory: true)
        let marker = stage.appendingPathComponent("selected-app")
        let fm = FileManager.default
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let suite = "app.blip.smoke.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let ranking = AppRanking(defaults: defaults)
        let launcher = Launcher(ranking: ranking)
        var catalog: [InstalledApp]?
        let index = AppIndex(writableRoots: [folder], systemRoots: []) {
            catalog = $0
            launcher.update($0)
        }
        require(spin { catalog?.isEmpty == true }, "Initial nonexistent Applications folder did not index")
        _ = try fixture("Demo Utility", in: folder.appendingPathComponent("Utilities"), marker: marker)
        let ghostty = try fixture("Ghostty", in: folder, marker: marker)
        _ = try fixture("GitHub Desktop", in: nested, marker: marker)
        require(spin { catalog?.count == 3 }, "Expected all three apps, including the app in Utilities")
        require(catalog?.map(\.folder) == [.utilities, .installed, .nested], "Incorrect source folder priority")
        func candidate(_ name: String, _ folder: AppFolder) -> InstalledApp {
            InstalledApp(url: stage.appendingPathComponent(name + ".app"), name: name, icon: NSImage(), folder: folder)
        }
        let terminal = candidate("Terminal", .utilities)
        let choices = [terminal, candidate("Terraria", .installed), candidate("Text Terminal", .installed)]
        require(ranking.results(for: "ter", in: choices).map(\.name) == ["Terraria", "Terminal", "Text Terminal"],
                "Folder priority must break ties without overriding prefix matches")
        ranking.record(terminal.url, for: "Ter")
        ranking.record(terminal.url, for: "ter")
        let restored = AppRanking(defaults: defaults)
        require(restored.results(for: "TER", in: choices).first?.name == "Terminal", "Preference did not persist")
        require(restored.results(for: "te", in: choices).first?.name == "Terraria", "Preference leaked to another query")
        require(restored.results(for: "ter", in: choices + [candidate("Ter", .utilities)]).first?.name == "Ter",
                "Learned preference displaced an exact match")
        let words = [candidate("Inset", .installed), candidate("System Settings", .system)]
        require(ranking.results(for: "set", in: words).first?.name == "System Settings", "Word prefix lost to substring")

        launcher.show()
        let window = app.windows.first { $0.title == "blip" && $0.isVisible }!
        let content = window.contentView!
        let table = find(NSTableView.self, in: content)!
        require(window.isKeyWindow && window.firstResponder is NSTextView, "Search did not focus its editor immediately")
        let collapsed = window.frame
        let screen = window.screen!
        require(collapsed.maxY == screen.frame.maxY && abs(collapsed.midX - screen.frame.midX) <= 1,
                "Launcher should attach to the top center")
        require(collapsed.height == screen.safeAreaInsets.top + 56, "Search should clear the camera")
        func settled() -> Bool { content.layer?.mask?.animation(forKey: "reveal") == nil }
        func inMotion() -> Bool {
            guard let mask = content.layer?.mask as? CAShapeLayer,
                  let height = mask.presentation()?.path?.boundingBox.height else { return false }
            return height > screen.safeAreaInsets.top && height < collapsed.height
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            require(spin(until: inMotion), "Notch did not expand")
        }
        require(spin(until: settled), "Notch did not finish opening")
        try screenshot(window, at: output.appendingPathComponent("Blip-notch.png"))

        key("x", code: 7, window: window)
        key("a", code: 0, window: window, modifiers: .command)
        key("g", code: 5, window: window)
        key("h", code: 4, window: window)
        require(table.numberOfRows == 2 && table.selectedRow == 0, "Prefix and fuzzy matches not both visible")
        require(window.frame.maxY == collapsed.maxY && window.frame.width == collapsed.width &&
                window.frame.height > collapsed.height, "Results should expand downward without shifting or widening the search bar")
        func selectedName() -> String? {
            (table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue
        }
        require(selectedName() == "Ghostty", "Prefix should outrank fuzzy match")
        require(spin(until: settled), "Results did not expand")
        try screenshot(window, at: output.appendingPathComponent("Blip-results.png"))
        key("\u{f701}", code: 125, window: window)
        require(selectedName() == "GitHub Desktop", "Down did not select second app")
        key("\u{f700}", code: 126, window: window)
        require(selectedName() == "Ghostty", "Up did not reselect first app")
        key("x", code: 7, window: window)
        require(table.numberOfRows == 0, "Expected results to collapse")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            var sampledShrink = false
            require(spin {
                if let mask = content.layer?.mask as? CAShapeLayer,
                   let edge = mask.presentation()?.path?.boundingBox.maxY, edge > collapsed.height {
                    require(edge <= window.frame.height + 0.5, "Window clipped the moving bottom corners")
                    sampledShrink = true
                }
                return settled() && window.frame == collapsed
            } && sampledShrink, "Results did not retract cleanly")
        }
        key("\u{1b}", code: 53, window: window)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            require(spin(until: inMotion), "Escape did not retract into the notch")
        }
        require(spin { !window.isVisible }, "Escape did not dismiss")
        launcher.toggle()
        require(window.isVisible && window.frame.height == collapsed.height, "Reopen did not reset to just search")
        launcher.toggle()
        require(spin { !window.isVisible }, "Second toggle did not dismiss")

        _ = try fixture("Git Helper", in: nested, marker: marker)
        try fm.removeItem(at: ghostty)
        require(spin { catalog?.map(\.name) == ["Demo Utility", "Git Helper", "GitHub Desktop"] }, "Nested install or removal did not refresh")
        launcher.show()
        key("x", code: 7, window: window)
        require(table.numberOfRows == 0 && window.frame == collapsed, "Unmatched query should keep results collapsed")
        require(spin(until: settled), "Typing interrupted opening")
        try screenshot(window, at: output.appendingPathComponent("Blip-no-match.png"))
        key("\r", code: 36, window: window)
        require(window.isVisible, "Return on an unmatched query must not dismiss")
        key("\u{1b}", code: 53, window: window)
        launcher.show()
        for (character, code) in [("g", UInt16(5)), ("t", 17), ("d", 2)] {
            key(character, code: code, window: window)
        }
        require(table.numberOfRows == 1 && selectedName() == "GitHub Desktop", "Noncontiguous fuzzy query must find GitHub Desktop")
        key("\r", code: 36, window: window)
        require(spin { !window.isVisible }, "Return did not dismiss")
        require(spin { (try? String(contentsOf: marker, encoding: .utf8)) == "GitHub Desktop" }, "Selected app did not execute")
        require(spin { (defaults.array(forKey: "recentLaunches") as? [[String]])?.first?.first == "gtd" },
                "Successful launch was not learned")
        print("PASS: notch launcher, fuzzy ranking, arrow selection, Escape, Return launched the selected app, live nested installs and removals")
        withExtendedLifetime(index) {}

        var realCatalog: [InstalledApp]?
        let realIndex = AppIndex { realCatalog = $0 }
        require(spin { realCatalog != nil }, "Could not index installed apps")
        let installed = realCatalog!
        let finder = installed.first { $0.url.lastPathComponent == "Finder.app" }
        require(finder?.rank(InstalledApp.searchKey("finder"))?.tier == 0,
                "Finder should be an exact match in the default catalog")
        require(Set(installed.map { $0.name.lowercased() }).count == installed.count, "Duplicate display names")
        if fm.fileExists(atPath: "/Applications/Safari.app") {
            require(installed.contains { $0.url.lastPathComponent == "Safari.app" }, "Missing Safari")
        }
        let system = ranking.results(for: "sys", in: installed).map(\.name)
        if system.contains("System Information") && system.contains("System Settings") {
            require(system.firstIndex(of: "System Settings")! < system.firstIndex(of: "System Information")!,
                    "System Settings should outrank System Information")
        }
        print("PASS: query learning, word prefixes, folder priority, deduplication; sys: \(system)")
        let queries = ["a", "gh", "chr", "gtd", "safari", "zzzz"]
        var hits = 0
        var elapsed: [Double] = []
        for i in 0..<180 {
            let query = queries[i % queries.count]
            let start = DispatchTime.now().uptimeNanoseconds
            hits += ranking.results(for: query, in: installed).count
            elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000)
        }
        elapsed.sort()
        print(String(format: "App ranking: %d installed apps, %.1f μs p95 per query (%d total matches)", installed.count, elapsed[170], hits))
        withExtendedLifetime(realIndex) {}

        launcher.update(installed)
        launcher.show()
        key("g", code: 5, window: window)
        key("h", code: 4, window: window)
        require(spin(until: settled), "Results did not settle")
        if table.numberOfRows > 0 { try screenshot(window, at: output.appendingPathComponent("Blip-results.png")) }
        key("a", code: 0, window: window, modifiers: .command)
        key("a", code: 0, window: window)
        require(table.numberOfRows == 3, "A broad query should show only the top three results")
        key("\u{1b}", code: 53, window: window)

        require(spin { !window.isVisible }, "Results did not retract")
        let package = stage.appendingPathComponent("extracted/blip.app")
        let bundleID = Bundle(url: package)!.bundleIdentifier!
        let alreadyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        if alreadyRunning {
            print("Skipped global shortcut: another Blip instance is running")
        } else {
            let shortcut = GlobalShortcut { launcher.toggle() }
            if let binding = shortcut.binding {
                print("PASS: macOS registered \(binding)")
                if CGPreflightPostEventAccess() {
                    func pressShortcut() {
                        for down in [true, false] {
                            let event = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: down)!
                            event.flags = binding == "⌘Space" ? .maskCommand : .maskAlternate
                            event.post(tap: .cghidEventTap)
                        }
                    }
                    pressShortcut()
                    require(spin { window.isVisible }, "Global hotkey did not show the panel")
                    pressShortcut()
                    require(spin { !window.isVisible }, "Global hotkey did not hide the panel")
                    print("PASS: system shortcut toggled the panel twice")
                } else {
                    print("Manual check: macOS has not granted synthetic global key posting")
                }
            } else {
                print("Manual check: both hotkeys are occupied")
            }
            withExtendedLifetime(shortcut) {}
        }

        var signingError: Error?
        var extracted: NSRunningApplication?
        let launch = NSWorkspace.OpenConfiguration()
        launch.activates = false
        launch.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: package, configuration: launch) { app, error in
            DispatchQueue.main.async { extracted = app; signingError = error }
        }
        require(spin { extracted?.isFinishedLaunching == true || signingError != nil }, "Extracted package did not start")
        require(extracted != nil, "Extracted package could not launch: \(String(describing: signingError))")
        let packagedApp = extracted!
        defer { packagedApp.terminate() }
        func packageHasWindow() -> Bool {
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
            return windows?.contains { $0[kCGWindowOwnerPID as String] as? pid_t == packagedApp.processIdentifier } == true
        }
        let startedSilently = !packageHasWindow()
        if startedSilently && !alreadyRunning {
            NSWorkspace.shared.openApplication(at: package, configuration: .init()) { _, _ in }
            let reopened = spin(until: packageHasWindow)
            if !reopened { packagedApp.terminate() }
            require(reopened, "Reopening the packaged app did not show its panel")
            print("PASS: extracted package reopened to the search panel")
        } else if alreadyRunning {
            print("Skipped reopen: Launch Services may route it to an existing Blip instance")
        }
        if !startedSilently { packagedApp.terminate() }
        require(startedSilently, "Packaged launcher should start with no visible window")
        print("PASS: signed app extracted from ZIP started silently")

        let probe = QuitProbe()
        app.delegate = probe
        launcher.show()
        for (character, code) in [("q", UInt16(12)), ("u", 32), ("i", 34), ("t", 17),
                                  (" ", 49), ("b", 11), ("l", 37), ("i", 34), ("p", 35)] {
            key(character, code: code, window: window)
        }
        require(!probe.requested && window.isVisible, "Typing Quit Blip must not quit before Return")
        key("\r", code: 36, window: window)
        require(probe.requested, "Quit Blip followed by Return did not request termination")
        print("PASS: Quit Blip requests termination only after Return")
    } catch {
        FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
        exit(1)
    }
}
