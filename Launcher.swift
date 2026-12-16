import AppKit

private final class SearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    // The top edge is deliberately inside the menu bar, behind the camera.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            if event.charactersIgnoringModifiers == "q" {
                NSApp.terminate(nil)
                return true
            }
            if event.charactersIgnoringModifiers == "a", let editor = firstResponder as? NSTextView {
                editor.selectAll(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private let selectionGray = NSColor(white: 76.0 / 255.0, alpha: 1)

private final class ResultHighlight: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        selectionGray.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 13, yRadius: 13).fill()
    }
}

private final class ResultCell: NSTableCellView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let icon = NSImageView(frame: .zero)
        icon.imageScaling = .scaleProportionallyUpOrDown
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        imageView = icon
        textField = label
        addSubview(icon)
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        imageView?.frame = NSRect(x: 11, y: (bounds.height - 24) / 2, width: 24, height: 24)
        textField?.frame = NSRect(x: 45, y: (bounds.height - 20) / 2, width: max(0, bounds.width - 56), height: 20)
    }
}

final class Launcher: NSObject, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let searchWidth: CGFloat = 400
    private static let searchTop: CGFloat = 6
    private static let searchHeight: CGFloat = searchTop + 40 + 10
    private static let rowHeight: CGFloat = 40
    private static let inset: CGFloat = 7
    private let panel = SearchPanel(contentRect: NSRect(x: 0, y: 0, width: searchWidth, height: searchHeight),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let silhouette = CAShapeLayer()
    private let controls = FlippedView()
    private let searchBar = FlippedView()
    private var notchSize = NSSize.zero
    private var isOpen = false
    private var session = 0
    private let results = FlippedView()
    private let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "")
    private var catalog: [InstalledApp] = []
    private var matches: [InstalledApp] = []
    private let ranking: AppRanking

    init(ranking: AppRanking = AppRanking()) {
        self.ranking = ranking
        super.init()
        panel.delegate = self
        panel.title = "blip"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        let content = FlippedView(frame: panel.contentView!.bounds)
        panel.contentView = content

        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor
        content.layer?.mask = silhouette
        controls.wantsLayer = true
        content.addSubview(controls)
        controls.addSubview(results)
        searchBar.wantsLayer = true
        searchBar.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        searchBar.layer?.cornerRadius = 14
        searchBar.layer?.cornerCurve = .continuous
        controls.addSubview(searchBar)
        let magnifier = NSImageView(frame: NSRect(x: 13, y: 11, width: 18, height: 18))
        magnifier.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        magnifier.imageScaling = .scaleProportionallyUpOrDown
        magnifier.contentTintColor = .secondaryLabelColor
        searchBar.addSubview(magnifier)
        results.isHidden = true

        field.font = .systemFont(ofSize: 18)
        field.textColor = .labelColor
        field.placeholderAttributedString = NSAttributedString(string: "Search apps…", attributes: [
            .font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor(white: 0.61, alpha: 1)
        ])
        field.setAccessibilityLabel("Search apps")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.sendsActionOnEndEditing = false
        field.delegate = self
        searchBar.addSubview(field)
        panel.initialFirstResponder = field

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.rowHeight = Self.rowHeight
        table.usesAutomaticRowHeights = false
        table.focusRingType = .none
        table.setAccessibilityLabel("Matching applications")
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(launchSelected)
        scroll.drawsBackground = false
        scroll.documentView = table
        results.addSubview(scroll)

        status.alignment = .right
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)
        searchBar.addSubview(status)
    }

    func update(_ apps: [InstalledApp]) {
        let selected = selectedApp?.url
        catalog = apps
        if isOpen {
            filter(selecting: selected)
        } else if !matches.isEmpty {
            matches.removeAll(keepingCapacity: true)
            table.reloadData()
        }
    }

    func toggle() { isOpen ? dismiss() : show() }

    func show() {
        guard !isOpen, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        session += 1
        let area = screen.frame
        let left = screen.auxiliaryTopLeftArea?.maxX ?? area.midX - 80
        let right = screen.auxiliaryTopRightArea?.minX ?? area.midX + 80
        notchSize = NSSize(width: right - left, height: screen.safeAreaInsets.top)
        let width = min(Self.searchWidth, area.width - 32)
        let height = max(notchSize.height + Self.searchHeight, panel.isVisible ? panel.frame.height : 0)
        panel.setFrame(NSRect(x: ((left + right - width) / 2).rounded(), y: area.maxY - height,
                              width: width, height: height), display: false)
        panel.ignoresMouseEvents = false
        field.stringValue = ""
        filter()
        isOpen = true
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertionPointColor = selectionGray
            editor.selectedTextAttributes[.backgroundColor] = selectionGray
        }
        animateNotch(opening: true)
    }

    private func dismiss() {
        guard isOpen else { return }
        isOpen = false
        panel.ignoresMouseEvents = true
        animateNotch(opening: false)
    }

    // Keep identical path segments at both sizes so Core Animation can morph the
    // shoulders and lower corners without scaling the text or the field editor.
    private func outline(_ size: NSSize) -> CGPath {
        let x = (panel.frame.width - size.width) / 2
        let end = panel.frame.width - x
        let h = size.height
        let lip = min(8, h / 3)
        let r = min(22, h / 2)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x, y: 0))
        path.addQuadCurve(to: CGPoint(x: x + lip, y: lip), control: CGPoint(x: x + lip, y: 0))
        path.addLine(to: CGPoint(x: x + lip, y: h - r))
        path.addQuadCurve(to: CGPoint(x: x + lip + r, y: h), control: CGPoint(x: x + lip, y: h))
        path.addLine(to: CGPoint(x: end - lip - r, y: h))
        path.addQuadCurve(to: CGPoint(x: end - lip, y: h - r), control: CGPoint(x: end - lip, y: h))
        path.addLine(to: CGPoint(x: end - lip, y: lip))
        path.addQuadCurve(to: CGPoint(x: end, y: 0), control: CGPoint(x: end - lip, y: 0))
        path.closeSubpath()
        return path
    }

    private func animateNotch(opening: Bool) {
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.0 : 0.24
        let reversing = silhouette.animation(forKey: "reveal") != nil
        let expanded = NSSize(width: panel.frame.width, height: controls.frame.maxY)
        let target = outline(opening ? expanded : notchSize)
        let morph = CABasicAnimation(keyPath: "path")
        let current = reversing ? silhouette.presentation()?.path : nil
        morph.fromValue = current ?? outline(opening ? notchSize : panel.frame.size)
        morph.toValue = target
        morph.timingFunction = opening ? CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.25, 1)
                                      : CAMediaTimingFunction(controlPoints: 0.75, 0, 0.8, 0.2)
        morph.duration = duration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if opening {
            trimAfterAnimation(to: expanded.height)
        } else {
            CATransaction.setCompletionBlock { [weak self, session] in
                guard let self, self.session == session, !self.isOpen else { return }
                self.panel.orderOut(nil)
                self.matches.removeAll(keepingCapacity: true)
                self.table.reloadData()
            }
        }
        silhouette.path = target
        silhouette.add(morph, forKey: "reveal")
        let fade = CABasicAnimation(keyPath: "opacity")
        let opacity = reversing ? controls.layer?.presentation()?.opacity : nil
        fade.fromValue = opacity ?? (opening ? 0 : 1)
        fade.duration = duration * 0.7
        controls.layer?.opacity = opening ? 1 : 0
        controls.layer?.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    private var selectedApp: InstalledApp? {
        let row = table.selectedRow
        return matches.indices.contains(row) ? matches[row] : nil
    }

    @objc private func launchSelected() {
        guard isOpen, let app = selectedApp else { return }
        let query = field.stringValue
        dismiss()
        NSWorkspace.shared.openApplication(at: app.url, configuration: .init()) { [ranking] running, error in
            if let error {
                NSLog("Blip could not open %@: %@", app.url.path, error.localizedDescription)
            } else if running != nil {
                DispatchQueue.main.async { ranking.record(app.url, for: query) }
            }
        }
    }

    private var hasQuitCommand: Bool {
        field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("Quit blip") == .orderedSame
    }

    private func filter(selecting selected: URL? = nil) {
        matches = hasQuitCommand ? [] : ranking.results(for: field.stringValue, in: catalog)
        let count = matches.count
        // Resizing can synchronously lay out rows; publish the new count first.
        table.reloadData()
        let feedback = hasQuitCommand ? "↵ Quit" : ""
        layout(rows: count, feedback: feedback)
        if count > 0 {
            let row = selected.flatMap { url in matches.firstIndex { $0.url == url } } ?? 0
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    private func setPanelHeight(_ height: CGFloat) {
        let frame = panel.frame
        if height != frame.height {
            panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height), display: false)
        }
        silhouette.frame = panel.contentView!.bounds
    }

    // Shrinking the window before the mask finishes cuts off its rounded bottom.
    // A new query or a reopen can supersede the pending shrink.
    private func trimAfterAnimation(to height: CGFloat) {
        guard height < panel.frame.height else { return }
        CATransaction.setCompletionBlock { [weak self, session] in
            guard let self, self.session == session, self.isOpen, self.controls.frame.maxY == height,
                  self.silhouette.animation(forKey: "reveal") == nil else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.setPanelHeight(height)
            CATransaction.commit()
        }
    }

    private func layout(rows: Int, feedback: String) {
        let listHeight = CGFloat(rows) * Self.rowHeight + 2 * Self.inset
        let height = notchSize.height + Self.searchHeight + (rows > 0 ? listHeight : 0)
        let width = panel.frame.width
        let changed = height != controls.frame.maxY
        controls.frame = NSRect(x: 18, y: notchSize.height, width: width - 36, height: height - notchSize.height)
        searchBar.frame = NSRect(x: 0, y: Self.searchTop, width: controls.bounds.width, height: 40)
        let feedbackWidth: CGFloat = feedback.isEmpty ? 0 : 64
        field.frame = NSRect(x: 39, y: 8, width: searchBar.bounds.width - 51 - feedbackWidth, height: 24)
        status.stringValue = feedback
        status.isHidden = feedback.isEmpty
        if !feedback.isEmpty {
            status.frame = NSRect(x: searchBar.bounds.width - 12 - feedbackWidth, y: 13, width: feedbackWidth, height: 14)
        }
        results.isHidden = rows == 0
        if rows > 0 {
            results.frame = NSRect(x: 0, y: Self.searchHeight, width: controls.bounds.width, height: listHeight)
            scroll.frame = NSRect(x: 0, y: 0, width: results.bounds.width, height: CGFloat(rows) * Self.rowHeight)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        setPanelHeight(motion ? max(height, panel.frame.height) : height)
        let target = outline(NSSize(width: width, height: height))
        if isOpen && changed && motion {
            trimAfterAnimation(to: height)
            // A query can arrive before the initial reveal finishes.
            let resize = CABasicAnimation(keyPath: "path")
            resize.fromValue = silhouette.presentation()?.path ?? silhouette.path
            resize.toValue = target
            resize.duration = 0.15
            resize.timingFunction = CAMediaTimingFunction(name: .easeOut)
            silhouette.add(resize, forKey: "reveal")
        }
        silhouette.path = target
        CATransaction.commit()
    }

    func windowDidResignKey(_ notification: Notification) { dismiss() }
    func controlTextDidChange(_ notification: Notification) { if isOpen { filter() } }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard isOpen else { return true }
        if textView.hasMarkedText() { return false }
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        case #selector(NSResponder.insertNewline(_:)):
            if hasQuitCommand { NSApp.terminate(nil) }
            else { launchSelected() }
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            if !matches.isEmpty {
                let step = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
                let row = min(max(0, table.selectedRow + step), matches.count - 1)
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ResultHighlight(frame: .zero)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("result")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ResultCell ?? ResultCell(frame: .zero)
        cell.identifier = id
        let app = matches[row]
        cell.imageView?.image = app.icon
        cell.textField?.stringValue = app.name
        return cell
    }
}
