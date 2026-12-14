import UIKit
import NibFormat
import NibStore
import NibEditing
import NibTips

// MARK: Zoom capsule and minimap

@MainActor protocol MinimapProvider: AnyObject {
    /// Board rect the minimap shows: everything on the board and the screen.
    var minimapWorld: CGRect { get }
    var minimapVisible: CGRect { get }
    func minimapImage(world: CGRect, size: CGSize) -> UIImage?
}

/// The dark capsule at the bottom left: zoom readout (a menu: Zoom In, Zoom Out, Zoom to Fit Content,
/// Zoom to 100%) and the minimap toggle; the minimap grows above it inside the same rounded panel.
final class BoardZoomCapsule: UIView {
    let readout = UIButton(type: .system)
    let minimapButton = UIButton(type: .system)
    let minimap = BoardMinimap()
    private var minimapHeight: NSLayoutConstraint!
    var onZoomIn: (() -> Void)?
    var onZoomOut: (() -> Void)?
    var onFit: (() -> Void)?
    var onActualSize: (() -> Void)?
    private(set) var minimapShown = false

    /// Dark #2A2D2E, light #F5F5F5.
    static let fill = EditorPalette.adaptive(dark: UIColor(red: 0x2A / 255, green: 0x2D / 255, blue: 0x2E / 255, alpha: 1),
                                             light: UIColor(white: 0xF5 / 255, alpha: 1))
    static let ink = EditorPalette.adaptive(dark: UIColor(white: 1, alpha: 0.72), light: UIColor(white: 0, alpha: 0.45))

    /// The minimap button, a rounded square with a dotted cross (not a filled tile), on
    /// the 22 pt box the drawn glyph had.
    static let minimapGlyph: UIImage = NibIcon.glyph("minimap", pointSize: 17.5) ?? UIImage()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Self.fill
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 3)
        // Follows the appearance: light in light mode.
        layer.borderWidth = 0.5
        layer.borderColor = UIColor(white: 0, alpha: 0.12).cgColor

        var c = UIButton.Configuration.plain()
        c.baseForegroundColor = Self.ink
        c.attributedTitle = AttributedString("100%", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15)]))
        readout.configuration = c
        readout.showsMenuAsPrimaryAction = true
        readout.accessibilityIdentifier = "zoom_level_button"
        // Text-only rows in this order, also when the menu opens upward.
        readout.preferredMenuElementOrder = .fixed
        readout.menu = UIMenu(children: [
            UIAction(title: "Zoom In") { [weak self] _ in self?.onZoomIn?() },
            UIAction(title: "Zoom Out") { [weak self] _ in self?.onZoomOut?() },
            UIAction(title: "Zoom to Fit Content") { [weak self] _ in self?.onFit?() },
            UIAction(title: "Zoom to 100%") { [weak self] _ in self?.onActualSize?() },
        ])
        var m = UIButton.Configuration.plain()
        m.image = Self.minimapGlyph
        m.baseForegroundColor = Self.ink
        minimapButton.configuration = m
        // The same outline icon, only a lighter tile behind it while the minimap is open.
        minimapButton.configurationUpdateHandler = { b in
            var c = b.configuration
            c?.background.backgroundColor = .clear
            c?.baseForegroundColor = Self.ink
            b.configuration = c
        }
        minimapButton.accessibilityIdentifier = "minimap_button"
        minimapButton.accessibilityLabel = "Minimap"
        if InputStyleMode.isPointerFirst { minimapButton.toolTip = "Minimap" }
        minimapButton.addAction(UIAction { [weak self] _ in self?.toggleMinimap() }, for: .primaryActionTriggered)
        let divider = UIView()
        divider.backgroundColor = EditorPalette.ink(0.14)
        minimap.isHidden = true
        for v in [readout, minimapButton, divider, minimap] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        minimapHeight = minimap.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            minimap.topAnchor.constraint(equalTo: topAnchor),
            minimap.leadingAnchor.constraint(equalTo: leadingAnchor),
            minimap.trailingAnchor.constraint(equalTo: trailingAnchor),
            minimapHeight,
            readout.topAnchor.constraint(equalTo: minimap.bottomAnchor),
            readout.leadingAnchor.constraint(equalTo: leadingAnchor),
            readout.bottomAnchor.constraint(equalTo: bottomAnchor),
            readout.widthAnchor.constraint(equalToConstant: 96),
            readout.heightAnchor.constraint(equalToConstant: 44),
            divider.leadingAnchor.constraint(equalTo: readout.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.centerYAnchor.constraint(equalTo: readout.centerYAnchor),
            divider.heightAnchor.constraint(equalTo: readout.heightAnchor),
            minimapButton.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            minimapButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            minimapButton.centerYAnchor.constraint(equalTo: readout.centerYAnchor),
            minimapButton.widthAnchor.constraint(equalToConstant: 43),
            minimapButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(zoom: CGFloat) {
        let text = "\(Int((zoom * 100).rounded()))%"
        var c = readout.configuration
        c?.attributedTitle = AttributedString(text, attributes: AttributeContainer([.font: UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)]))
        readout.configuration = c
        readout.accessibilityValue = text
        if minimapShown { minimap.setNeedsLayout() }
    }

    func toggleMinimap() {
        minimapShown.toggle()
        minimap.isHidden = false
        minimapHeight.constant = minimapShown ? 114 : 0
        if minimapShown { minimap.setNeedsContent() }
        NibMotion.animate(NibMotion.panel, animations: { self.superview?.layoutIfNeeded() }) { _ in
            self.minimap.isHidden = !self.minimapShown
        }
        minimapButton.isSelected = minimapShown
    }
}

/// The board in miniature with the screen's rectangle; drag to move the screen, double tap to fit.
final class BoardMinimap: UIView {
    weak var provider: (any MinimapProvider)?
    var onPan: ((CGPoint) -> Void)?
    var onDoubleTap: (() -> Void)?
    private let content = UIImageView()
    private let viewport = UIView()
    private var world: CGRect = .null
    private var contentTask: Task<Void, Never>?
    private var needsContent = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        // A grey panel, the screen as a filled blue-grey rounded
        // rectangle, and the board's content as light blocks on it.
        backgroundColor = EditorPalette.adaptive(dark: UIColor(white: 91 / 255, alpha: 1), light: UIColor(white: 236 / 255, alpha: 1))
        content.contentMode = .scaleToFill
        viewport.backgroundColor = EditorPalette.adaptive(dark: UIColor(red: 77 / 255, green: 95 / 255, blue: 108 / 255, alpha: 1),
                                                          light: UIColor(red: 202 / 255, green: 220 / 255, blue: 233 / 255, alpha: 1))
        viewport.layer.cornerRadius = 12
        viewport.layer.cornerCurve = .continuous
        viewport.isUserInteractionEnabled = false
        addSubview(viewport)
        addSubview(content)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        addGestureRecognizer(tap)
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        tap.require(toFail: double)
        accessibilityIdentifier = "board.minimap"
        isAccessibilityElement = true
        accessibilityLabel = "Minimap"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The board changed: redraw the miniature soon (in the background scheduler's turn).
    func setNeedsContent() {
        needsContent = true
        setNeedsLayout()
    }

    private func mapRect() -> CGRect {
        guard !world.isNull, bounds.width > 0, bounds.height > 0 else { return .zero }
        let inset = bounds.insetBy(dx: 0, dy: 8)
        let s = min(inset.width / world.width, inset.height / world.height)
        let w = world.width * s, h = world.height * s
        return CGRect(x: inset.midX - w / 2, y: inset.midY - h / 2, width: w, height: h)
    }

    private func toMap(_ r: CGRect) -> CGRect {
        let m = mapRect()
        guard m.width > 0 else { return .zero }
        let s = m.width / world.width
        return CGRect(x: m.minX + (r.minX - world.minX) * s, y: m.minY + (r.minY - world.minY) * s, width: r.width * s, height: r.height * s)
    }

    private func toWorld(_ p: CGPoint) -> CGPoint {
        let m = mapRect()
        guard m.width > 0 else { return .zero }
        let s = world.width / m.width
        return CGPoint(x: world.minX + (p.x - m.minX) * s, y: world.minY + (p.y - m.minY) * s)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let provider, bounds.height > 20 else { return }
        let newWorld = provider.minimapWorld
        if newWorld != world { world = newWorld; needsContent = true }
        content.frame = mapRect()
        viewport.frame = toMap(provider.minimapVisible).intersection(bounds)
        if needsContent { renderContent() }
    }

    private func renderContent() {
        needsContent = false
        contentTask?.cancel()
        let size = mapRect().size
        guard size.width > 1 else { return }
        let world = self.world
        contentTask = Task { [weak self] in
            // Waits while the pen is down or the board scrolls (`WorkScheduler`), then draws on main.
            _ = try? await WorkScheduler.shared.run(.thumbnails) { try await Task.sleep(for: .milliseconds(300)) }
            guard let self, !Task.isCancelled, let provider = self.provider else { return }
            self.content.image = provider.minimapImage(world: world, size: size)?.withRenderingMode(.alwaysTemplate)
            self.content.tintColor = EditorPalette.adaptive(dark: UIColor(red: 157 / 255, green: 171 / 255, blue: 184 / 255, alpha: 1),
                                                            light: UIColor(red: 150 / 255, green: 170 / 255, blue: 188 / 255, alpha: 1))
        }
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) { onPan?(toWorld(g.location(in: self))) }
    @objc private func tapped(_ g: UITapGestureRecognizer) { onPan?(toWorld(g.location(in: self))) }
    @objc private func doubleTapped() { onDoubleTap?() }
}

extension WhiteboardViewController: MinimapProvider {
    var minimapWorld: CGRect {
        let content = boardView.contentBounds
        let visible = boardView.visibleBoardRect
        let r = content.isNull ? visible : content.union(visible)
        return r.insetBy(dx: -r.width * 0.05 - 20, dy: -r.height * 0.05 - 20)
    }

    var minimapVisible: CGRect { boardView.visibleBoardRect }

    func minimapImage(world: CGRect, size: CGSize) -> UIImage? {
        let content = boardView.contentBounds
        guard !content.isNull, world.width > 0 else { return nil }
        let scale = size.width * 2 / world.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let px = CGSize(width: size.width * 2, height: size.height * 2)
        // Content points (the board's model as it is): `world` moves by the extent instead of every stroke.
        let drawn = boardView.ink.model.strokes
        let e = boardView.extent
        let inkWorld = world.offsetBy(dx: e, dy: e)
        let items = boardView.items
        func mapped(_ f: CGRect) -> CGRect {
            let r = CGRect(x: (f.minX - world.minX) * scale, y: (f.minY - world.minY) * scale, width: f.width * scale, height: f.height * scale)
            // Never thinner than 2 px, so far-out content still shows.
            return r.insetBy(dx: min(0, (r.width - 2) / 2), dy: min(0, (r.height - 2) / 2))
        }
        return UIGraphicsImageRenderer(size: px, format: format).image { ctx in
            let c = ctx.cgContext
            // Objects as blocks, ink as its stroke bounds; tinted by the minimap (a template image).
            c.setFillColor(UIColor(white: 1, alpha: 0.85).cgColor)
            for item in items {
                guard let f = BoardItems.frame(item) else { continue }
                c.fill(mapped(f))
            }
            c.setFillColor(UIColor(white: 1, alpha: 1).cgColor)
            // Ink as its own lines (its bounds read as flat grey bars), sampled about
            // every 2 px of the map, at least 1.5 px wide. A very large board keeps the cheap bounds.
            guard drawn.count <= 2500 else {
                for stroke in drawn { c.fill(mapped(stroke.bounds.offsetBy(dx: -e, dy: -e))) }
                return
            }
            c.setStrokeColor(UIColor.white.cgColor)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            let step = max(0.5, 2 / scale)
            for stroke in drawn {
                var first = true
                var width: CGFloat = 0
                var last = CGPoint(x: CGFloat.nan, y: .nan)
                let pts = stroke.pagePoints
                for (k, p) in pts.enumerated() {
                    let w = CGPoint(x: p.x, y: p.y)
                    // About every `step` board points, and the last point (as PencilKit's interpolation by distance).
                    if !first, k != pts.count - 1, hypot(w.x - last.x, w.y - last.y) < step { continue }
                    last = w
                    let q = CGPoint(x: (w.x - inkWorld.minX) * scale, y: (w.y - inkWorld.minY) * scale)
                    if first { c.move(to: q); first = false } else { c.addLine(to: q) }
                    width = max(width, CGFloat(2 * p.r))
                }
                guard !first else { continue }
                c.setLineWidth(max(1.5, width * scale))
                c.strokePath()
            }
        }
    }
}

// MARK: Boards sidebar

@MainActor protocol BoardsSidebarDelegate: AnyObject {
    var boards: [BoardMeta] { get }
    var current: BoardMeta? { get }
    var thumbnails: [String: UIImage] { get }
    var package: WhiteboardPackage? { get }
    func sidebarSelect(_ id: String)
    func addBoard()
    func renameBoard(_ id: String)
    func duplicateBoard(_ id: String)
    func deleteBoard(_ id: String)
    func exportBoard(_ id: String)
    /// Move to... and Open in New Window.
    func showBoardMoveSheet(_ id: String)
    func openBoardInNewWindow(_ id: String)
    func setSidebar(shown: Bool)
    func currentThumbnail() -> UIImage
}

final class BoardsSidebar: UIView, UITableViewDataSource, UITableViewDelegate {
    static let width: CGFloat = 375
    weak var delegate: (any BoardsSidebarDelegate)?
    private let table = UITableView(frame: .zero, style: .plain)
    let segments = UISegmentedControl(  // internal for the Audio segment (KindRecordings.swift)
        items: [BoardsSidebar.boardsGlyph, BoardsSidebar.transcriptsGlyph])
    private var diskThumbs: [String: UIImage] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "board.sidebar"
        // Black in dark mode; the notebook sidebar's light grey in light mode.
        backgroundColor = EditorPalette.adaptive(dark: .black, light: UIColor(white: 0.957, alpha: 1))
        let more = ChromeButton.make(symbol: "ellipsis", id: "dotsHorizontal + sidebar", label: "More", pointSize: 17)
        more.showsMenuAsPrimaryAction = true
        more.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
            guard let d = self?.delegate else { return done([]) }
            done([UIAction(title: "Add Board", image: UIImage(systemName: "plus")) { _ in d.addBoard() }])
        }])
        let close = ChromeButton.make(symbol: "xmark", id: "close", label: "Close", pointSize: 17) { [weak self] in
            self?.delegate?.setSidebar(shown: false)
        }
        segments.selectedSegmentIndex = 0
        segments.setEnabled(false, forSegmentAt: 1)
        segments.accessibilityIdentifier = "whiteboard boards"
        segments.subviews.first?.accessibilityLabel = "Boards"
        // "Boards" centred between More and Close.
        let title = UILabel()
        title.text = "Boards"
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = .label
        title.accessibilityTraits = .header
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.separatorStyle = .singleLine
        table.separatorColor = EditorPalette.ink(0.18)
        // Rows 61 pt, separators from 16 pt to 16 pt short of the edge.
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        table.rowHeight = 61
        table.register(UITableViewCell.self, forCellReuseIdentifier: "board")
        for v in [more, close, title, segments, table] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            more.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            // At 11 inch, header, segments and rows were 10.5 pt high.
            more.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            more.widthAnchor.constraint(equalToConstant: 36), more.heightAnchor.constraint(equalToConstant: 45),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            close.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            close.widthAnchor.constraint(equalToConstant: 36), close.heightAnchor.constraint(equalToConstant: 45),
            title.centerXAnchor.constraint(equalTo: centerXAnchor),
            title.centerYAnchor.constraint(equalTo: close.centerYAnchor),
            segments.topAnchor.constraint(equalTo: topAnchor, constant: 70),
            segments.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            segments.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            segments.heightAnchor.constraint(equalToConstant: 33),
            table.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 16),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func reload() {
        table.reloadData()
        guard let d = delegate, let pkg = d.package else { return }
        let ids = d.boards.map(\.id).filter { diskThumbs[$0] == nil && d.thumbnails[$0] == nil }
        guard !ids.isEmpty else { return }
        Task { [weak self] in
            let url = await pkg.url
            for id in ids {
                let file = url.appending(path: Page.thumbnailPath(for: PageID(id)))
                if let d = try? PackageFiles.read(file), let img = UIImage(data: d) { self?.diskThumbs[id] = img }
            }
            self?.table.reloadData()
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { (delegate?.boards.count ?? 0) + 1 }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "board", for: indexPath)
        cell.backgroundColor = .clear
        cell.accessoryView = nil
        cell.backgroundConfiguration = nil
        var config = UIListContentConfiguration.cell()
        // 60 x 45 thumbnails at 11 inch; the default margins squeezed them to 40 pt.
        config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
        guard let d = delegate else { return cell }
        if indexPath.row == d.boards.count {
            // The plus in a thumbnail-sized tile, blue text.
            config.text = "Add Board"
            config.image = Self.addTile
            config.imageProperties.maximumSize = CGSize(width: 60, height: 44)
            config.imageToTextPadding = 15
            config.textProperties.font = .systemFont(ofSize: PopoverMetrics.rowFont)
            config.textProperties.color = Self.blue
            cell.accessibilityIdentifier = "Add Board"
        } else {
            let b = d.boards[indexPath.row]
            let isCurrent = b.id == d.current?.id
            config.text = b.title
            // The current board's row is a full-width #1A1D1E band with a blue title and
            // a blue outline round its thumbnail; other rows are plain.
            config.textProperties.color = isCurrent ? Self.blue : .label
            if isCurrent {
                var bg = UIBackgroundConfiguration.listCell()
                bg.backgroundColor = EditorPalette.panel
                cell.backgroundConfiguration = bg
            }
            config.textProperties.font = .systemFont(ofSize: PopoverMetrics.rowFont)
            let thumb = isCurrent ? d.currentThumbnail() : (d.thumbnails[b.id] ?? diskThumbs[b.id])
            let picture = (thumb ?? Self.swatch(b.background)).preparingThumbnail(of: CGSize(width: 120, height: 90)) ?? Self.swatch(b.background)
            config.image = Self.framed(picture, current: isCurrent)
            config.imageProperties.maximumSize = CGSize(width: 60, height: 45)
            config.imageToTextPadding = 15
            let menu = UIButton(type: .system)
            menu.setImage(UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)),
                          for: .normal)
            menu.tintColor = .label
            menu.frame = CGRect(x: 0, y: 0, width: 50, height: 36)  // chevron 36 pt from the edge
            menu.accessibilityLabel = "Board options"
            menu.accessibilityIdentifier = "board.menu.\(indexPath.row)"
            let id = b.id
            let canDelete = d.boards.count > 1
            // Rename, Duplicate, Move to..., Export, Open in New Window, in the dark
            // popover under the chevron with its arrow up (not a compact system menu).
            // Delete stays last, Nib's own row.
            menu.addAction(UIAction { [weak self, weak menu] _ in
                guard let self, let menu else { return }
                let items = [
                    DarkRowMenuItem(id: "board.menu.rename", title: "Rename", symbol: "character.cursor.ibeam") { [weak self] in
                        self?.delegate?.renameBoard(id)
                    },
                    DarkRowMenuItem(id: "board.menu.duplicate", title: "Duplicate", symbol: "duplicate") { [weak self] in
                        self?.delegate?.duplicateBoard(id)
                    },
                    DarkRowMenuItem(id: "board.menu.move", title: "Move to...", symbol: "move", enabled: canDelete) { [weak self] in
                        self?.delegate?.showBoardMoveSheet(id)
                    },
                    DarkRowMenuItem(id: "board.menu.export", title: "Export", symbol: "square.and.arrow.up") { [weak self] in
                        self?.delegate?.exportBoard(id)
                    },
                    DarkRowMenuItem(id: "board.menu.newWindow", title: "Open in New Window", symbol: "macwindow.badge.plus",
                                    enabled: WindowOpener.supportsMultipleWindows) { [weak self] in
                        self?.delegate?.openBoardInNewWindow(id)
                    },
                    DarkRowMenuItem(id: "board.menu.delete", title: "Delete", symbol: "trash", destructive: true,
                                    enabled: canDelete) { [weak self] in
                        self?.delegate?.deleteBoard(id)
                    },
                ].filter {
                    // iPhone: one window only, so Open in New Window is left out rather than dimmed.
                    !(PhoneLayout.isOn && $0.id == "board.menu.newWindow")
                }
                DarkRowMenuPopover.present(items, from: menu, arrow: .up)
            }, for: .primaryActionTriggered)
            cell.accessoryView = menu
            cell.accessibilityIdentifier = "board.row.\(indexPath.row)"
        }
        cell.contentConfiguration = config
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let d = delegate else { return }
        if indexPath.row == d.boards.count { d.addBoard() } else { d.sidebarSelect(d.boards[indexPath.row].id) }
    }

    /// The segment icons: a board and Transcripts (a page with lines and a microphone;
    /// recordings are not in Nib, so that segment is disabled), on the 20 pt box the drawn glyphs had.
    static let boardsGlyph: UIImage = NibIcon.glyph("whiteboard", pointSize: 16) ?? UIImage()

    static let transcriptsGlyph: UIImage = NibIcon.glyph("transcripts", pointSize: 16) ?? UIImage()

    /// The sidebar's blue (#3896DF).
    static let blue = UIColor(red: 0x38 / 255, green: 0x96 / 255, blue: 0xDF / 255, alpha: 1)

    /// A 60 x 44 dark tile with a thin blue plus.
    static var addTile: UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 60, height: 44)).image { _ in
            EditorPalette.adaptive(dark: UIColor(red: 0x1A / 255, green: 0x1D / 255, blue: 0x1E / 255, alpha: 1),
                                   light: UIColor(white: 0.88, alpha: 1)).setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 60, height: 44), cornerRadius: 6).fill()
            let plus = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .light))?
                .withTintColor(blue, renderingMode: .alwaysOriginal)
            plus?.draw(at: CGPoint(x: 30 - (plus?.size.width ?? 0) / 2, y: 22 - (plus?.size.height ?? 0) / 2))
        }
    }

    /// The board thumbnail in a 60 x 45 rounded frame; the current board's has a blue outline.
    static func framed(_ image: UIImage, current: Bool) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 60, height: 45)).image { _ in
            let r = CGRect(x: 0, y: 0, width: 60, height: 45)
            let path = UIBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 5)
            UIColor.white.setFill()
            path.fill()
            path.addClip()
            let s = min(r.width / max(1, image.size.width), r.height / max(1, image.size.height))
            let w = image.size.width * s, h = image.size.height * s
            image.draw(in: CGRect(x: (r.width - w) / 2, y: (r.height - h) / 2, width: w, height: h))
            if current {
                blue.setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
        }
    }

    static func swatch(_ bg: BoardBackground) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 64, height: 48)).image { ctx in
            bg.color.rgba.uiColor.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        }
    }
}

extension WhiteboardViewController: BoardsSidebarDelegate {
    func sidebarSelect(_ id: String) {
        // iPhone: the list covers the board, so a pick closes it (as the notebook viewer's pages list).
        if PhoneLayout.isOn, isSidebarShown, !search.isPanelShown { setSidebar(shown: false) }
        guard id != current?.id, let meta = boards.first(where: { $0.id == id }) else { return }
        Task { await show(board: meta) }
    }

    func currentThumbnail() -> UIImage {
        let image = renderThumbnail(size: CGSize(width: 128, height: 96))
        if let id = current?.id { thumbnails[id] = image }
        return image
    }

    func exportBoard(_ id: String) { presentExport(selected: id) }
}

// MARK: First-run tip

extension WhiteboardViewController: TipPresenter {
    static let templatesTipID = "whiteboard.templatesTip"

    /// The board's first-run tip under + (`maybeShowTemplatesTip`), a `NibTipView` with the Line and wash board drawing
    /// (study-board-tip: a board with three sticky notes and an arrow), through the tip rules (onboarding L3: the
    /// board presents it itself). DEBUG `-NibBoardPanel tip` (layout audit) shows it as it is.
    func showTemplatesTip() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NibBoardPanel") {
            _ = presentTemplatesTip()
            return
        }
        #endif
        AppTips.request(.boardTemplates, presenter: self)
    }

    /// Any other action (a tap on the board, +, a tool) puts the tip away, as a popover would.
    func dismissTemplatesTip() {
        if AppTips.center.current == .boardTemplates {
            AppTips.center.dismiss(.tapOutside)
        } else if let up = NibTipView.current(in: view), up.tip.id == Self.templatesTipID {
            up.dismiss(.withdrawn)
        }
    }

    func showTip(_ id: TipID, forced: Bool) -> Bool {
        guard id == .boardTemplates, view.window != nil else { return false }
        return presentTemplatesTip()
    }

    func hideTip(_ id: TipID, reason: TipDismissReason) {
        guard let up = NibTipView.current(in: view), up.tip.id == Self.templatesTipID else { return }
        up.dismiss(.withdrawn)
    }

    private func presentTemplatesTip() -> Bool {
        let content = TipID.boardTemplates.content
        let tip = NibTip(id: Self.templatesTipID, title: content.title, text: content.text, drawing: content.drawing)
        // + hidden (a narrow window): the tip shows at the top centre under the bars, like any tip with no control.
        let plus = topBar.addPageButton
        let anchor: NibTipAnchor = plus.window != nil && !plus.isHidden && plus.alpha > 0.01 ? .view(plus) : .none
        NibTipView.show(tip, anchor: anchor, in: view,
                        onEvent: { event in EditorViewController.tipViewEvent(event, id: .boardTemplates) })
        return true
    }
}

/// Template previews drawn from their items, cached.
@MainActor enum BlueprintThumbnails {
    private static var cache: [String: UIImage] = [:]

    static func image(for b: Blueprint, size: CGSize) -> UIImage {
        let key = "\(b.id)@\(Int(size.width))x\(Int(size.height))"
        if let hit = cache[key] { return hit }
        // Gallery cards are colour blocks, not small renders
        // of the board. Titles, labels and words go; fills and notes are drawn in saturated colours
        // (translucent fills keep their transparency, so overlaps still read); strokes stay.
        let art = b.build().compactMap(cardArt)
        let bounds = art.compactMap(BoardItems.frame).reduce(CGRect.null) { $0.union($1) }
        let pad = max(bounds.width, bounds.height) * 0.06
        let box = bounds.insetBy(dx: -pad, dy: -pad)
        let scale = min(size.width / box.width, size.height / box.height)
        let offset = CGPoint(x: box.midX - size.width / 2 / scale, y: box.midY - size.height / 2 / scale)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            PageObjectsRenderer.draw(art, in: ctx.cgContext, scale: scale, offset: offset, assetRoot: nil)
        }
        cache[key] = image
        return image
    }

    /// One template item as gallery card art: nil for words (titles and labels), fills saturated.
    private static func cardArt(_ item: PageItem) -> PageItem? {
        switch item {
        case .text(var t):
            guard let bg = t.style.background else { return nil }
            t.text = ""
            t.runs = []
            t.style.background = saturated(bg)
            t.style.shadow = false
            return .text(t)
        case .shape(var sh):
            sh.label = nil
            sh.fill = sh.fill.map(saturated)
            if sh.fill != nil, sh.shape != .line { sh.stroke = nil }
            return .shape(sh)
        default:
            return item
        }
    }

    /// Nib's pastel template colours pushed to strong ones: saturation at least 0.62, brightness at
    /// most 0.93, the same hue. Fills at 40% opacity or more (SWOT boxes, Venn circles) move halfway
    /// to opaque, so they read as blocks while overlaps still show; fainter ones (column backgrounds
    /// under notes) keep theirs. Greys stay grey.
    static func saturated(_ c: RGBA) -> RGBA {
        var h: CGFloat = 0, sat: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
        guard c.uiColor.getHue(&h, saturation: &sat, brightness: &br, alpha: &a), sat > 0.08 else { return c }
        let alpha = a >= 0.4 && a < 1 ? a + (1 - a) / 2 : a
        return RGBA(UIColor(hue: h, saturation: max(sat, 0.62), brightness: min(br, 0.93), alpha: alpha))
    }
}
