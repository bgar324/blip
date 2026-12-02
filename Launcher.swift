import AppKit

private final class SearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }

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

private final class ResultHighlight: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor(srgbRed: 0.07, green: 0.29, blue: 0.54, alpha: 1).setFill()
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
    private static let searchWidth: CGFloat = 520
    private static let searchHeight: CGFloat = 50
    private static let rowHeight: CGFloat = 40
    private static let inset: CGFloat = 7
    private let panel = SearchPanel(contentRect: NSRect(x: 0, y: 0, width: searchWidth, height: searchHeight),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let results = FlippedView()
    private let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "")
    private var catalog: [InstalledApp] = []
    private var indexed = false
    private var matches: [(index: Int, tier: Int, cost: Int)] = []

    override init() {
        super.init()
        panel.delegate = self
        panel.title = "blip"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        let content = FlippedView(frame: panel.contentView!.bounds)
        panel.contentView = content

        content.wantsLayer = true
        content.layer?.cornerRadius = Self.searchHeight / 2
        content.layer?.masksToBounds = true
        content.layer?.backgroundColor = NSColor(srgbRed: 0.115, green: 0.116, blue: 0.123, alpha: 1).cgColor
        content.layer?.borderWidth = 1
        content.layer?.borderColor = NSColor(white: 1, alpha: 0.08).cgColor
        content.addSubview(results)
        results.isHidden = true

        field.font = .systemFont(ofSize: 21)
        field.textColor = .labelColor
        field.placeholderAttributedString = NSAttributedString(string: "Search applications…", attributes: [
            .font: NSFont.systemFont(ofSize: 21), .foregroundColor: NSColor(white: 0.61, alpha: 1)
        ])
        field.setAccessibilityLabel("Search applications")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.sendsActionOnEndEditing = false
        field.delegate = self
        content.addSubview(field)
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
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        results.addSubview(scroll)

        status.alignment = .left
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 14)
        results.addSubview(status)
    }

    func update(_ apps: [InstalledApp]) {
        let selected = selectedApp?.url
        catalog = apps
        indexed = true
        if panel.isVisible { filter(selecting: selected) }
    }

    func toggle() { panel.isVisible ? dismiss() : show() }

    func show() {
        guard !panel.isVisible else { return }
        // Keep the pill anchored while results grow downward on the cursor's display.
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            let width = min(Self.searchWidth, area.width - 32)
            panel.setFrame(NSRect(x: (area.midX - width / 2).rounded(), y: (area.maxY - area.height * 0.22 - Self.searchHeight).rounded(),
                                  width: width, height: Self.searchHeight), display: false)
        }
        field.stringValue = ""
        filter()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    private func dismiss() {
        panel.orderOut(nil)
        if !matches.isEmpty {
            matches.removeAll(keepingCapacity: true)
            table.reloadData()
        }
    }

    private var selectedApp: InstalledApp? {
        let row = table.selectedRow
        return matches.indices.contains(row) ? catalog[matches[row].index] : nil
    }

    @objc private func launchSelected() {
        guard let app = selectedApp else { return }
        dismiss()
        NSWorkspace.shared.openApplication(at: app.url, configuration: .init()) { _, error in
            if let error { NSLog("Blip could not open %@: %@", app.url.path, error.localizedDescription) }
        }
    }

    private var hasQuitCommand: Bool {
        field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("Quit blip") == .orderedSame
    }

    private func filter(selecting selected: URL? = nil) {
        let query = InstalledApp.searchKey(field.stringValue)
        matches.removeAll(keepingCapacity: true)
        if !query.isEmpty && !hasQuitCommand {
            for (index, app) in catalog.enumerated() {
                if let rank = app.rank(query) { matches.append((index, rank.tier, rank.cost)) }
            }
            matches.sort { ($0.tier, $0.cost, $0.index) < ($1.tier, $1.cost, $1.index) }
        }
        let count = matches.count
        // Resizing can synchronously lay out rows; publish the new count first.
        table.reloadData()
        layout(showResults: !query.isEmpty, rows: min(count, 7))
        if count > 0 {
            let row = selected.flatMap { url in matches.firstIndex { catalog[$0.index].url == url } } ?? 0
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    private func layout(showResults: Bool, rows: Int) {
        let listHeight = max(1, CGFloat(rows)) * Self.rowHeight + 2 * Self.inset
        let height = Self.searchHeight + (showResults ? listHeight : 0)
        let frame = panel.frame
        let width = frame.width
        if height != frame.height {
            panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - height, width: width, height: height), display: false)
        }
        field.frame = NSRect(x: 20, y: (Self.searchHeight - 26) / 2, width: width - 40, height: 26)
        results.isHidden = !showResults
        guard showResults else { return }
        results.frame = NSRect(x: 0, y: Self.searchHeight, width: width, height: listHeight)
        scroll.frame = results.bounds.insetBy(dx: Self.inset, dy: Self.inset)
        scroll.isHidden = rows == 0
        status.isHidden = rows != 0
        if rows == 0 {
            status.frame = NSRect(x: 21, y: 18, width: width - 42, height: 18)
            status.stringValue = hasQuitCommand ? "Press Return to quit blip" :
                (indexed ? "No matching applications" : "Finding applications…")
        }
        if height != frame.height { panel.invalidateShadow() }
    }

    func windowDidResignKey(_ notification: Notification) { dismiss() }
    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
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
        let app = catalog[matches[row].index]
        cell.imageView?.image = app.icon
        cell.textField?.stringValue = app.name
        return cell
    }
}
