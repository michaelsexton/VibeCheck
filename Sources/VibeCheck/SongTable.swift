import AppKit
import MusicCore
import SwiftUI

/// The table of all songs. SwiftUI's `Table` compares every row whenever the songs change, which takes
/// many seconds in a large library; AppKit's only ever looks at the rows on screen.
struct SongTable: NSViewRepresentable {
    let songs: [Track]
    /// Changes whenever `songs` does.
    let version: Int
    let preferTags: Bool
    @Binding var sortOrder: [TrackComparator]
    @Binding var selection: Set<Track.ID>
    /// Whether the keyboard starts out in the table rather than in a text field near it.
    var takesFocus = false
    /// What to say about each song, in a column of its own.
    var note: ((Track) -> String)?
    let open: (Track.ID) -> Void
    /// The menu for these songs.
    let menu: (Set<Track.ID>) -> [NSMenuItem]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let table = SongTableView()
        for column in Column.allCases where column != .note || note != nil {
            let item = NSTableColumn(identifier: .init(column.rawValue))
            item.title = column.title
            item.minWidth = column.widths.minimum
            item.width = column.widths.ideal
            if column != .note { item.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true) }
            table.addTableColumn(item)
        }
        coordinator.table = table
        table.style = .inset
        table.rowHeight = 24
        table.usesAutomaticRowHeights = false
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.autosaveName = note == nil ? "Songs" : "Health"
        table.autosaveTableColumns = true
        // Last, because restoring the saved columns also restores an old sort order.
        table.sortDescriptors = sortOrder.map { NSSortDescriptor(key: $0.field.rawValue, ascending: $0.order == .forward) }
        table.dataSource = coordinator
        table.delegate = coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.openClicked)
        table.openSelected = { [weak coordinator] in coordinator?.openSelected() }
        table.takesFocus = takesFocus
        table.menu = NSMenu()
        table.menu?.delegate = coordinator
        table.setAccessibilityLabel("Songs")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator, old = coordinator.parent
        coordinator.parent = self
        guard let table = scroll.documentView as? NSTableView else { return }
        if !coordinator.isLoaded || old.version != version || old.preferTags != preferTags {
            coordinator.isLoaded = true
            table.reloadData()
            coordinator.showSelection(in: table)
        } else if coordinator.shownSelection != selection {
            coordinator.showSelection(in: table)
        }
    }

    enum Column: String, CaseIterable {
        case title, artist, note, album, bpm, key, genre, quality, duration

        var title: String {
            switch self {
            case .bpm: "BPM"
            case .duration: "Time"
            case .note: "Details"
            default: rawValue.capitalized
            }
        }

        var widths: (minimum: CGFloat, ideal: CGFloat) {
            switch self {
            case .title: (120, 210)
            case .artist: (90, 140)
            case .album: (80, 140)
            case .bpm: (48, 60)
            case .key: (90, 120)
            case .genre: (60, 90)
            case .duration: (44, 52)
            case .quality: (60, 90)
            case .note: (150, 300)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: SongTable
        weak var table: NSTableView?
        var isLoaded = false
        /// The part of the selection that is among the songs in the table.
        private(set) var shownSelection: Set<Track.ID> = []
        private var isUpdating = false

        init(_ parent: SongTable) { self.parent = parent }

        func numberOfRows(in tableView: NSTableView) -> Int { parent.songs.count }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, let kind = Column(rawValue: column.identifier.rawValue), parent.songs.indices.contains(row) else { return nil }
            let cell = table.makeView(withIdentifier: column.identifier, owner: nil) as? SongCell ?? SongCell(column.identifier)
            if kind == .note {
                cell.show(note: parent.note?(parent.songs[row]) ?? "")
            } else {
                cell.show(parent.songs[row], kind, preferTags: parent.preferTags)
            }
            return cell
        }

        func tableView(_ table: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
            column?.identifier.rawValue == Column.title.rawValue ? parent.songs[row].title : nil
        }

        func tableView(_ table: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            let order = table.sortDescriptors.compactMap { descriptor in
                descriptor.key.flatMap(TrackComparator.Field.init).map { TrackComparator($0, descriptor.ascending ? .forward : .reverse) }
            }
            if order != parent.sortOrder { parent.sortOrder = order }
        }

        func showSelection(in table: NSTableView) {
            var rows = IndexSet()
            if !parent.selection.isEmpty {
                for (row, song) in parent.songs.enumerated() where parent.selection.contains(song.id) { rows.insert(row) }
            }
            isUpdating = true
            table.selectRowIndexes(rows, byExtendingSelection: false)
            isUpdating = false
            shownSelection = parent.selection
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let table = notification.object as? NSTableView else { return }
            shownSelection = Set(table.selectedRowIndexes.map { parent.songs[$0].id })
            parent.selection = shownSelection
        }

        @objc func openClicked(_ table: NSTableView) {
            if parent.songs.indices.contains(table.clickedRow) { parent.open(parent.songs[table.clickedRow].id) }
        }

        func openSelected() { if shownSelection.count == 1, let id = shownSelection.first { parent.open(id) } }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table, parent.songs.indices.contains(table.clickedRow) else { return }
            // As in Finder, clicking outside the selection acts on what was clicked.
            let clicked = parent.songs[table.clickedRow].id
            menu.items = parent.menu(table.isRowSelected(table.clickedRow) ? shownSelection : [clicked])
        }
    }
}

private final class SongTableView: NSTableView {
    var takesFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard takesFocus, let window else { return }
        if !window.isVisible { window.initialFirstResponder = self }
        // A list that the user is moving through, such as the sidebar, keeps it.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder === window || window.firstResponder is NSText else { return }
            window.makeFirstResponder(self)
        }
    }

    var openSelected: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        event.charactersIgnoringModifiers == "\r" ? openSelected() : super.keyDown(with: event)
    }
}

private final class SongCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    /// The color of the key shown, and how many characters it applies to.
    private var keyColor: NSColor?
    private var codeLength = 0

    init(_ identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let digits = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private static let boldDigits = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)

    func show(_ song: Track, _ column: SongTable.Column, preferTags: Bool) {
        label.font = Self.font
        label.textColor = .labelColor
        alphaValue = 1
        keyColor = nil
        switch column {
        case .title: text(song.title)
        case .artist: text(song.artist)
        case .album: text(song.album ?? "")
        case .genre:
            let guess = song.suggestedGenres
            guard !guess.isEmpty else { return text(song.genre ?? "") }
            // The question mark is the same as for a key that isn't certain.
            label.textColor = .secondaryLabelColor
            text("\(guess[0]) ?", help: "Sounds like \(guess.joined(separator: ", ")). " + (song.genre.map { "It’s tagged “\($0)”." } ?? "It has no genre tag."))
        case .duration:
            label.font = Self.digits
            label.textColor = .secondaryLabelColor
            text(time(song.duration))
        case .quality:
            guard let format = song.format else { return text("") }
            label.font = Self.digits
            label.textColor = song.problem != nil ? .systemRed : format.quality == .low ? .systemOrange : .secondaryLabelColor
            text(format.isLossless ? format.label : "\(format.kbps) kbps", help: [format.label, song.problem?.explanation].compactMap { $0 }.joined(separator: ". "))
        case .note: break
        case .bpm:
            guard let bpm = song.bpmLabel(preferTags: preferTags) else { return pending(song) }
            label.font = Self.digits
            text(bpm.text, help: bpm.help)
        case .key:
            guard let key = song.keyLabel(preferTags: preferTags) else { return pending(song) }
            keyColor = key.color
            let style = NSMutableParagraphStyle()
            style.tabStops = [NSTextTab(textAlignment: .left, location: 34)]
            style.lineBreakMode = .byTruncatingTail
            let value = NSMutableAttributedString(string: key.camelot, attributes: [
                .font: Self.boldDigits, .foregroundColor: isSelected ? NSColor.labelColor : key.color, .paragraphStyle: style])
            codeLength = value.length
            value.append(NSAttributedString(string: "\t" + key.name, attributes: [
                .font: Self.font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style]))
            label.attributedStringValue = value
            label.toolTip = key.help
            alphaValue = key.isUnsure ? 0.6 : 1
        }
    }

    func show(note: String) {
        label.font = Self.font
        label.textColor = .labelColor
        text(note, help: note)
    }

    private var isSelected: Bool { backgroundStyle == .emphasized }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            // Key colors would be hard to read on the selection's own color.
            guard let keyColor, backgroundStyle != oldValue else { return }
            let value = NSMutableAttributedString(attributedString: label.attributedStringValue)
            value.addAttribute(.foregroundColor, value: isSelected ? NSColor.labelColor : keyColor, range: NSRange(location: 0, length: codeLength))
            label.attributedStringValue = value
        }
    }

    private func text(_ value: String, help: String? = nil) {
        label.stringValue = value
        label.toolTip = help
    }

    private func pending(_ song: Track) {
        label.textColor = .tertiaryLabelColor
        text(song.pendingLabel.text, help: song.pendingLabel.help)
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, enabled: Bool = true, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(chosen), keyEquivalent: "")
        target = self
        isEnabled = enabled
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    @objc private func chosen() { run() }
}
