import Cocoa
import QuartzCore

// DropShelf: a shelf that holds files while you switch desktops (Spaces).
// Shake the pointer while dragging files to call it, drop them on it,
// switch desktops, then drag them out. It hides itself when it is empty.

let shelfWidth: CGFloat = 124
let headerHeight: CGFloat = 30
let stackHeight: CGFloat = 108
let rowHeight: CGFloat = 84
let footerHeight: CGFloat = 24
let maxVisibleRows = 6

// MARK: - Spring animation

/// Bounce a layer-backed view's layer from `scale` (about its centre, lifted by `lift`) to rest.
func springIn(_ view: NSView, from scale: CGFloat, lift: CGFloat = 0, delay: Double = 0,
              stiffness: CGFloat = 320, damping: CGFloat = 13) {
    view.wantsLayer = true
    guard let layer = view.layer else { return }
    let cx = view.bounds.width / 2, cy = view.bounds.height / 2
    var t = CATransform3DMakeTranslation(cx, cy + lift, 0)
    t = CATransform3DScale(t, scale, scale, 1)
    t = CATransform3DTranslate(t, -cx, -cy, 0)

    let spring = CASpringAnimation(keyPath: "transform")
    spring.fromValue = NSValue(caTransform3D: t)
    spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
    spring.mass = 1
    spring.stiffness = stiffness
    spring.damping = damping
    spring.initialVelocity = 0
    spring.duration = spring.settlingDuration
    spring.beginTime = CACurrentMediaTime() + delay
    spring.fillMode = .backwards
    layer.add(spring, forKey: "spring")
}

// MARK: - Shared helpers

private let iconCache = NSCache<NSString, NSImage>()

/// A file's icon, fetched once per path.
func fileIcon(for url: URL) -> NSImage {
    let key = url.path as NSString
    if let hit = iconCache.object(forKey: key) { return hit }
    let icon = NSWorkspace.shared.icon(forFile: url.path)
    icon.size = NSSize(width: 64, height: 64)
    iconCache.setObject(icon, forKey: key)
    return icon
}

/// Centred text. Pass a truncating mode for a single line that must fit.
func centredStyle(_ lineBreak: NSLineBreakMode = .byWordWrapping) -> NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineBreakMode = lineBreak
    return style
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Dragging out

/// Anything that can be dragged out of the shelf (one item, or the whole stack).
class DragSourceView: NSView, NSDraggingSource {
    weak var shelf: ShelfController?
    private var downPoint: NSPoint?
    private var dragging = false

    func urlsToDrag() -> [URL] { [] }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let start = downPoint else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
        let urls = urlsToDrag()
        guard !urls.isEmpty else { return }
        dragging = true

        let local = convert(p, from: nil)
        var items: [NSDraggingItem] = []
        for (i, url) in urls.enumerated() {
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let off = CGFloat(min(i, 6)) * 4
            item.setDraggingFrame(
                NSRect(x: local.x - 24 + off, y: local.y - 24 - off, width: 48, height: 48),
                contents: fileIcon(for: url))
            items.append(item)
        }
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        downPoint = nil
        dragging = false
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.move, .copy, .link, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        downPoint = nil
        dragging = false
        // A file leaves the shelf only once it has really moved (its old path is gone). After a copy
        // it stays, so it can be dropped somewhere else too. A move that finishes later is caught by
        // the shelf's regular check.
        if operation != [] {
            shelf?.refresh()
        }
    }
}

/// One row of the expanded list.
final class ItemView: DragSourceView {
    let url: URL

    init(url: URL, frame: NSRect) {
        self.url = url
        super.init(frame: frame)
        wantsLayer = true

        let iv = NSImageView(frame: NSRect(x: (frame.width - 48) / 2, y: 26, width: 48, height: 48))
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.image = fileIcon(for: url)
        addSubview(iv)

        let label = NSTextField(labelWithString: url.lastPathComponent)
        label.font = .systemFont(ofSize: 10.5)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.frame = NSRect(x: 4, y: 6, width: frame.width - 8, height: 15)
        addSubview(label)

        toolTip = url.path

        let menu = NSMenu()
        let reveal = NSMenuItem(title: "Show in Finder", action: #selector(revealInFinder), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        let rm = NSMenuItem(title: "Remove from Shelf", action: #selector(removeSelf), keyEquivalent: "")
        rm.target = self
        menu.addItem(rm)
        self.menu = menu
    }

    required init?(coder: NSCoder) { fatalError() }

    override func urlsToDrag() -> [URL] { [url] }

    @objc func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func removeSelf() {
        shelf?.remove([url])
    }
}

/// The collapsed view: every file piled into one stack. Dragging it takes them all.
final class StackView: DragSourceView {
    var urls: [URL] = [] { didSet { needsDisplay = true } }

    private let tilts: [CGFloat] = [0, -9, 8, -15]
    private let shifts: [NSPoint] = [NSPoint(x: 0, y: 0), NSPoint(x: -7, y: 2),
                                     NSPoint(x: 8, y: 3), NSPoint(x: -3, y: 6)]

    override func urlsToDrag() -> [URL] { urls }

    override func hitTest(_ point: NSPoint) -> NSView? {
        urls.isEmpty ? nil : super.hitTest(point)
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        guard !urls.isEmpty else {
            let text = "Drop files\nhere" as NSString
            let style = centredStyle()
            text.draw(in: NSRect(x: 4, y: bounds.midY - 16, width: w - 8, height: 32),
                      withAttributes: [.font: NSFont.systemFont(ofSize: 11),
                                       .foregroundColor: NSColor.secondaryLabelColor,
                                       .paragraphStyle: style])
            return
        }

        let iconSize: CGFloat = 56
        let centre = NSPoint(x: w / 2, y: 26 + iconSize / 2 + 4)
        let shown = Array(urls.suffix(4).reversed()) // newest on top
        for i in stride(from: shown.count - 1, through: 0, by: -1) {
            let icon = fileIcon(for: shown[i])
            NSGraphicsContext.saveGraphicsState()
            let t = NSAffineTransform()
            t.translateX(by: centre.x + shifts[i].x, yBy: centre.y + shifts[i].y)
            t.rotate(byDegrees: tilts[i])
            t.concat()
            icon.draw(in: NSRect(x: -iconSize / 2, y: -iconSize / 2, width: iconSize, height: iconSize),
                      from: .zero, operation: .sourceOver, fraction: i == 0 ? 1 : 0.92)
            NSGraphicsContext.restoreGraphicsState()
        }

        if urls.count > 1 {
            let text = "\(urls.count)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: attrs)
            let bw = max(20, size.width + 10)
            let badge = NSRect(x: centre.x + iconSize / 2 - bw / 2 - 2,
                               y: centre.y + iconSize / 2 - 14, width: bw, height: 20)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 10, yRadius: 10).fill()
            text.draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2),
                      withAttributes: attrs)
        }

        let name = (urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items") as NSString
        let style = centredStyle(.byTruncatingMiddle)
        name.draw(in: NSRect(x: 6, y: 5, width: w - 12, height: 15),
                  withAttributes: [.font: NSFont.systemFont(ofSize: 10.5),
                                   .foregroundColor: NSColor.labelColor,
                                   .paragraphStyle: style])
    }
}

// MARK: - Dropping in

/// The whole shelf accepts file drops.
final class DropView: NSView {
    weak var shelf: ShelfController?
    var highlighted = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard highlighted else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 12, yRadius: 12)
        path.lineWidth = 3
        path.stroke()
    }

    private func operation(for sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingSource is DragSourceView { return [] } // our own drag
        let mask = sender.draggingSourceOperationMask
        if mask.contains(.generic) { return .generic }
        if mask.contains(.link) { return .link }
        return mask.contains(.copy) ? .copy : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = operation(for: sender)
        highlighted = op != []
        return op
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        operation(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { highlighted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: opts) as? [URL],
              !urls.isEmpty else { return false }
        shelf?.add(urls)
        return true
    }
}

final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - The shelf

final class ShelfController: NSObject {
    private(set) var urls: [URL] = []
    let panel: ShelfPanel
    private let effect: NSVisualEffectView
    private let root: DropView
    private let menuButton = NSButton()
    private let cancelButton = NSButton()
    private let stack = StackView(frame: .zero)
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let expandButton = NSButton()
    private var expanded = false
    /// Told the number of files whenever it changes (for the menu bar icon).
    var onCountChange: ((Int) -> Void)?

    override init() {
        // Only the top edge matters here: reload() sets the real height and keeps the top where it is.
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: screen.maxX - shelfWidth - 12, y: screen.midY + 140,
                           width: shelfWidth, height: 10)
        panel = ShelfPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        root = DropView(frame: NSRect(origin: .zero, size: frame.size))
        super.init()

        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false

        effect.material = .hudWindow
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        effect.autoresizingMask = [.width, .height]
        panel.contentView = effect

        root.shelf = self
        root.autoresizingMask = [.width, .height]
        effect.addSubview(root)

        menuButton.isBordered = false
        menuButton.image = NSImage(systemSymbolName: "chevron.down.circle.fill", accessibilityDescription: "Shelf menu")
        menuButton.imageScaling = .scaleProportionallyUpOrDown
        menuButton.contentTintColor = .secondaryLabelColor
        menuButton.target = self
        menuButton.action = #selector(showMenu)
        menuButton.toolTip = "AirDrop and more"
        root.addSubview(menuButton)

        cancelButton.isBordered = false
        cancelButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel")
        cancelButton.imageScaling = .scaleProportionallyUpOrDown
        cancelButton.contentTintColor = .secondaryLabelColor
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.toolTip = "Cancel: let go of the files and close the shelf (nothing is deleted)"
        root.addSubview(cancelButton)

        stack.shelf = self
        stack.wantsLayer = true
        root.addSubview(stack)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        root.addSubview(scroll)

        expandButton.isBordered = false
        expandButton.imageScaling = .scaleProportionallyDown
        expandButton.contentTintColor = .secondaryLabelColor
        expandButton.target = self
        expandButton.action = #selector(toggleExpanded)
        root.addSubview(expandButton)

        reload()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.followToPointerDisplay() }

        let ticker = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(ticker, forMode: .common)
    }

    // MARK: Following you to another display
    //
    // A window lives on one display, so a shelf left on one display does not show up on a desktop
    // or full-screen app of another. When you switch desktops, it moves to the display you switched on
    // (the one the pointer is on). Just moving the pointer over does not move it.

    private func followToPointerDisplay() {
        guard state == .summoned || state == .holding || state == .pinned,
              NSEvent.pressedMouseButtons == 0 else { return }
        let p = NSEvent.mouseLocation
        guard let to = NSScreen.screens.first(where: { $0.frame.contains(p) }) else { return }
        let b = to.visibleFrame
        var f = panel.frame

        if let from = panel.screen {
            guard to != from else { return }
            // Same place on the new display, measured from its edges.
            let a = from.visibleFrame
            let fx = (f.midX - a.minX) / a.width, fy = (f.maxY - a.minY) / a.height
            f.origin.x = b.minX + fx * b.width - f.width / 2
            f.origin.y = b.minY + fy * b.height - f.height
        } else {
            // Off every display (one was unplugged): put it at the right edge.
            f.origin.x = b.maxX - f.width - 12
            f.origin.y = b.midY + 140 - f.height
        }
        f.origin.x = min(max(f.origin.x, b.minX + 8), b.maxX - f.width - 8)
        f.origin.y = min(max(f.origin.y, b.minY + 8), b.maxY - f.height - 8)
        panel.setFrame(f, display: true)
        panel.orderFrontRegardless()
        springIn(effect, from: 0.55, stiffness: 340, damping: 15)
    }

    // MARK: Regular check (4 times a second)

    private var tickCount = 0
    private var mouseWasDown = false

    private func tick() {
        tickCount += 1

        // A shelf called by a shake belongs to that drag: once the mouse is let go and nothing
        // landed on it, it goes away, wherever the drag ended.
        let down = NSEvent.pressedMouseButtons != 0
        if state == .summoned && mouseWasDown && !down { hideLater(after: 0.4, ifStill: .summoned) }
        mouseWasDown = down

        // Once a second: let go of files that were moved or deleted since.
        if tickCount % 4 == 0, urls.contains(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            refresh()
        }
    }

    // MARK: Contents

    /// One spelling per file or folder: some apps give a folder with a trailing "/" and some without.
    private func normalised(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.path)
    }

    func add(_ new: [URL]) {
        var fresh: [URL] = []
        for u in new.map(normalised) where !urls.contains(u) && !fresh.contains(u) {
            fresh.append(u)
        }
        urls.append(contentsOf: fresh)
        reload()
        state = .holding // holding files: back to hiding itself once emptied, even if shown by hand
        present(at: nil)

        // The drop lands with a bounce: the pile (or the new rows) springs in, the panel gives a little.
        springIn(effect, from: 0.93, stiffness: 420, damping: 14)
        if expanded {
            let rows = list.subviews.compactMap { $0 as? ItemView }.filter { fresh.contains($0.url) }
            for (i, row) in rows.enumerated() {
                springIn(row, from: 0.4, lift: -18, delay: Double(i) * 0.05, stiffness: 300, damping: 11)
            }
            if let last = rows.last { list.scrollToVisible(last.frame) }
        } else {
            springIn(stack, from: 0.45, lift: 22, stiffness: 300, damping: 10)
        }
    }

    func remove(_ gone: [URL]) {
        urls.removeAll { gone.contains($0) }
        reload()
        if urls.isEmpty { hideLater(after: 0.45, ifStill: .holding) }
    }

    /// Drop files that no longer exist where they were (moved or deleted).
    func refresh() {
        remove([])
    }

    /// Cancel the carry: let go of every file and close the shelf at once. The files stay where they were.
    @objc func cancel() {
        urls.removeAll()
        reload()
        hide()
    }

    @objc func clear() {
        urls.removeAll()
        reload()
        if state == .pinned { state = .holding } // emptied: back to hiding itself
        hideLater(after: 0.2, ifStill: .holding)
    }

    @objc func toggleExpanded() {
        expanded.toggle()
        reload()
        if expanded {
            for (i, row) in list.subviews.enumerated() {
                springIn(row, from: 0.6, lift: -14, delay: Double(i) * 0.035, stiffness: 320, damping: 14)
            }
        } else {
            springIn(stack, from: 0.7, stiffness: 320, damping: 12)
        }
    }

    // MARK: Menu

    @objc func showMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let airdrop = NSMenuItem(title: "AirDrop", action: #selector(airDrop), keyEquivalent: "")
        airdrop.target = self
        airdrop.image = NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: nil)
        airdrop.isEnabled = !urls.isEmpty
        menu.addItem(airdrop)

        menu.addItem(.separator())
        let empty = NSMenuItem(title: "Empty Shelf", action: #selector(clear), keyEquivalent: "")
        empty.target = self
        empty.isEnabled = !urls.isEmpty
        menu.addItem(empty)
        let hideItem = NSMenuItem(title: "Hide Shelf", action: #selector(hide), keyEquivalent: "")
        hideItem.target = self
        menu.addItem(hideItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: menuButton)
    }

    @objc func airDrop() {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
    }

    // MARK: Showing and hiding
    //
    // One state says whether the shelf is up and why:
    //   hidden     not on screen (it may still hold files after "Hide Shelf")
    //   summoned   called by the gesture, still empty: goes away when that drag ends elsewhere
    //   holding    on screen because it holds files: goes away once it is emptied
    //   pinned     shown by hand from the menu bar: stays until hidden by hand
    //   fadingOut  on its way out

    private enum Visibility { case hidden, summoned, holding, pinned, fadingOut }
    private var state: Visibility = .hidden
    /// Tells a fade that was overtaken (by a show, or a newer fade) not to finish.
    private var fadeToken = 0

    /// The gesture: appear beside the pointer (screen coordinates).
    func summon(at point: NSPoint) {
        state = urls.isEmpty ? .summoned : .holding
        mouseWasDown = true // called mid-drag: the next release ends that drag
        present(at: point)
    }

    /// From the menu bar.
    @objc func toggle() {
        if state == .hidden || state == .fadingOut {
            state = .pinned
            present(at: nil)
        } else {
            hide()
        }
    }

    /// Hide now, whatever it holds. The files stay on the shelf.
    @objc func hide() {
        guard state != .hidden, state != .fadingOut else { return }
        state = .fadingOut
        fadeToken += 1
        let token = fadeToken
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self = self, self.fadeToken == token, self.state == .fadingOut else { return }
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
            self.state = .hidden
        })
    }

    /// Hide after a pause, unless something changed in the meantime.
    private func hideLater(after delay: Double, ifStill expected: Visibility) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.state == expected, self.urls.isEmpty else { return }
            self.hide()
        }
    }

    /// Put the panel on screen for the current state. With a point it appears beside it.
    private func present(at point: NSPoint?) {
        if let p = point {
            var f = panel.frame
            f.origin = NSPoint(x: p.x + 28, y: p.y - f.height / 2)
            let screen = NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main
            if let v = screen?.visibleFrame {
                if f.maxX > v.maxX - 8 { f.origin.x = p.x - 28 - f.width } // no room on the right
                f.origin.x = min(max(f.origin.x, v.minX + 8), v.maxX - f.width - 8)
                f.origin.y = min(max(f.origin.y, v.minY + 8), v.maxY - f.height - 8)
            }
            panel.setFrame(f, display: true)
        }

        // Stop a fade that is still running.
        fadeToken += 1
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1

        let wasVisible = panel.isVisible
        panel.orderFrontRegardless()
        if !wasVisible || point != nil {
            springIn(effect, from: 0.55, stiffness: 340, damping: 15)
        }
    }

    // MARK: Layout

    func reload() {
        urls.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
        let n = urls.count
        if n <= 1 { expanded = false }

        let bodyHeight = expanded ? CGFloat(min(n, maxVisibleRows)) * rowHeight : stackHeight
        let footer: CGFloat = n > 1 ? footerHeight : 6
        let height = headerHeight + bodyHeight + footer

        var f = panel.frame
        let top = f.maxY
        f.size = NSSize(width: shelfWidth, height: height)
        f.origin.y = top - height
        panel.setFrame(f, display: true)

        menuButton.frame = NSRect(x: 7, y: height - headerHeight + 5, width: 20, height: 20)
        cancelButton.frame = NSRect(x: shelfWidth - 27, y: height - headerHeight + 5, width: 20, height: 20)

        stack.isHidden = expanded
        stack.frame = NSRect(x: 0, y: footer, width: shelfWidth, height: stackHeight)
        stack.urls = urls

        scroll.isHidden = !expanded
        scroll.frame = NSRect(x: 0, y: footer, width: shelfWidth, height: bodyHeight)
        list.subviews.forEach { $0.removeFromSuperview() }
        if expanded {
            list.frame = NSRect(x: 0, y: 0, width: shelfWidth,
                                height: max(CGFloat(n) * rowHeight, bodyHeight))
            for (i, url) in urls.enumerated() {
                let row = ItemView(url: url, frame: NSRect(x: 0, y: CGFloat(i) * rowHeight,
                                                           width: shelfWidth, height: rowHeight))
                row.shelf = self
                list.addSubview(row)
            }
        }

        expandButton.isHidden = n <= 1
        expandButton.frame = NSRect(x: 0, y: 2, width: shelfWidth, height: footerHeight - 4)
        expandButton.image = NSImage(systemSymbolName: expanded ? "chevron.up" : "chevron.down",
                                     accessibilityDescription: expanded ? "Collapse" : "Expand")
        expandButton.toolTip = expanded ? "Stack the files again" : "Show every file"

        onCountChange?(n)
    }
}

// MARK: - The gesture: shake the pointer while dragging files

final class ShakeWatcher {
    var onShake: ((NSPoint) -> Void)?

    private let dragBoard = NSPasteboard(name: .drag)
    private var countAtMouseDown = 0
    private var checkedCount = -1
    private var draggingFiles = false

    private var lastX: CGFloat = 0
    private var direction: CGFloat = 0
    private var travel: CGFloat = 0
    private var reversals: [TimeInterval] = []
    private var lastFire: TimeInterval = 0

    func start() {
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            guard let self = self else { return }
            self.countAtMouseDown = self.dragBoard.changeCount
            self.draggingFiles = false
            self.resetShake()
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] _ in
            self?.dragged()
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            self?.draggingFiles = false
        }
    }

    private func resetShake() {
        lastX = NSEvent.mouseLocation.x
        direction = 0
        travel = 0
        reversals.removeAll()
    }

    private func dragged() {
        // A drag is under way once the drag pasteboard has changed since the mouse went down.
        let count = dragBoard.changeCount
        if count != countAtMouseDown && count != checkedCount {
            checkedCount = count
            let types = dragBoard.types ?? []
            draggingFiles = types.contains(.fileURL)
                || types.contains(NSPasteboard.PasteboardType("NSFilenamesPboardType"))
        }
        guard draggingFiles, count != countAtMouseDown else { return }

        let p = NSEvent.mouseLocation
        let dx = p.x - lastX
        lastX = p.x
        guard abs(dx) > 0.5 else { return }
        let dir: CGFloat = dx > 0 ? 1 : -1
        let now = ProcessInfo.processInfo.systemUptime

        if dir == direction {
            travel += abs(dx)
        } else {
            if travel >= 22 { reversals.append(now) } // a real change of direction, not jitter
            direction = dir
            travel = abs(dx)
        }
        reversals.removeAll { now - $0 > 0.7 }

        if reversals.count >= 3 && now - lastFire > 0.8 {
            lastFire = now
            reversals.removeAll()
            onShake?(p)
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var shelf: ShelfController!
    var statusItem: NSStatusItem!
    let shake = ShakeWatcher()

    func applicationDidFinishLaunching(_ note: Notification) {
        shelf = ShelfController()

        shake.onShake = { [weak self] point in self?.shelf.summon(at: point) }
        shake.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        shelf.onCountChange = { [weak self] n in self?.showCount(n) }
        showCount(shelf.urls.count)

        // `DropShelf --show` opens with the shelf already up (for testing).
        if CommandLine.arguments.contains("--show") { shelf.toggle() }

        let menu = NSMenu()
        let toggle = NSMenuItem(title: "Show / Hide Shelf", action: #selector(ShelfController.toggle), keyEquivalent: "")
        toggle.target = shelf
        menu.addItem(toggle)
        let clear = NSMenuItem(title: "Empty Shelf", action: #selector(ShelfController.clear), keyEquivalent: "")
        clear.target = shelf
        menu.addItem(clear)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit DropShelf", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    /// The menu bar icon fills in and shows a count while the shelf holds files, even when it is hidden.
    func showCount(_ n: Int) {
        guard let button = statusItem?.button else { return }
        let symbol = n > 0 ? "tray.and.arrow.down.fill" : "tray.and.arrow.down"
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "DropShelf") {
            button.image = image
            button.title = n > 0 ? "\(n)" : ""
        } else {
            button.title = n > 0 ? "▤ \(n)" : "▤"
        }
        button.toolTip = n > 0 ? "DropShelf is holding \(n) \(n == 1 ? "item" : "items")" : "DropShelf"
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
