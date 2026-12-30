import AppKit
import ServiceManagement
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let library = EmojiLibrary()
    let prefs = Preferences()
    let monitor = KeyboardMonitor()
    let hotKey = GlobalHotKey()
    let inline = InlineController()
    let localPacks = LocalContentPackStore()
    lazy var picker = PickerController(library: library, preferences: prefs, localPacks: localPacks)
    private var importingPack = false
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var targetApp: NSRunningApplication?
    private var permissionTimer: Timer?
    private var preferenceWindow: NSWindow?
    private var accessLabel: NSTextField?
    private var accessWasTrusted = false
    private var observers: [NSObjectProtocol] = []
    private var outsideMonitor: Any?
    private var hotKeyRegistered = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.popmoji.app")
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !others.isEmpty { NSApp.terminate(nil); return }
        setupMenu()
        picker.onChoose = { [weak self] in self?.chooseFromPicker($0) }
        picker.onEditLocalItem = { [weak self] in self?.editLocalItem($0) }
        picker.onSettings = { [weak self] in self?.showPreferences() }
        picker.onClose = { [weak self] in self?.monitor.reset() }
        inline.onChoose = { [weak self] item in self?.commitInline(item: item) }
        monitor.enabled = { [weak self] in self?.prefs.autocomplete == true }
        monitor.excluded = { [weak self] id in self?.prefs.excludedApps.contains(id) == true }
        monitor.isPickerVisible = { [weak self] in self?.picker.panel.isVisible == true }
        monitor.inlineContains = { [weak self] point in
            guard let self, self.inline.panel.isVisible else { return false }
            let converted = NSPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
            return self.inline.panel.frame.contains(converted)
        }
        monitor.onQuery = { [weak self] query in
            guard let self else { return }
            guard let query, !query.isEmpty else { self.inline.hide(); return }
            self.inline.show(query: query, results: self.library.search(query, aliases: self.prefs.aliases), tone: self.prefs.skinTone)
        }
        monitor.onNavigate = { [weak self] delta in self?.inline.navigate(delta) }
        monitor.onCommit = { [weak self] query in
            guard let self else { return false }
            let item = self.inline.query == query ? self.inline.selected : self.library.search(query, aliases: self.prefs.aliases).first
            guard let item else { return false }
            self.commitInline(item: item); return true
        }
        hotKey.action = { [weak self] in self?.togglePicker() }
        hotKeyRegistered = hotKey.register()
        monitor.start(); accessWasTrusted = Accessibility.trusted
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let trusted = Accessibility.trusted
            if trusted && !self.monitor.isRunning { self.monitor.start() }
            if !trusted && self.monitor.isRunning { self.monitor.stop() }
            if trusted != self.accessWasTrusted {
                self.accessWasTrusted = trusted; self.picker.refreshPermission(); self.updateAccessLabel()
            }
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            self.monitor.reset()
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
               app.processIdentifier != self.targetApp?.processIdentifier { self.picker.hide() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil, queue: .main) { [weak self] _ in self?.monitor.reset(); self?.picker.hide() })
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            if self?.picker.panel.isVisible == true { self?.picker.hide() }
        }
        if !CommandLine.arguments.contains("--background") { showPicker() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPicker(); return true
    }
    private func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: "Popmoji")
            button.toolTip = "Popmoji — emoji everywhere (⌃⌥Space)"
        }
        statusMenu = NSMenu(); statusMenu.delegate = self; statusItem.menu = statusMenu
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        addMenuItem("Open Popmoji                       ⌃⌥Space", action: #selector(openPickerMenu), to: menu)
        let autocomplete = addMenuItem("Autocomplete :shortcodes:", action: #selector(toggleAutocomplete), to: menu)
        autocomplete.state = prefs.autocomplete ? .on : .off
        let frontmost = NSWorkspace.shared.frontmostApplication
        if let app = frontmost, let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier {
            let excluded = prefs.excludedApps.contains(id)
            let item = addMenuItem("\(excluded ? "Enable" : "Disable") autocomplete in \(app.localizedName ?? id)", action: #selector(toggleExcluded(_:)), to: menu)
            item.representedObject = id
        }
        menu.addItem(.separator())
        let importItem = addMenuItem(importingPack ? "Importing Image Pack…" : "Import Image Pack…", action: #selector(importImagePack), to: menu)
        importItem.isEnabled = !importingPack
        addMenuItem("Manage Packs…", action: #selector(managePacks), to: menu).isEnabled = !importingPack
        addMenuItem("Restore Packs…", action: #selector(restorePackFolder), to: menu).isEnabled = !importingPack
        addMenuItem("Preferences…", action: #selector(showPreferences), to: menu)
        if !Accessibility.trusted { addMenuItem("Enable Accessibility…", action: #selector(enableAccessibility), to: menu) }
        menu.addItem(.separator())
        let stats = NSMenuItem(title: "\(library.all.count) emoji · \(prefs.insertions) picks", action: nil, keyEquivalent: "")
        menu.addItem(stats)
        addMenuItem("Quit Popmoji", action: #selector(quit), to: menu)
    }
    @discardableResult private func addMenuItem(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; menu.addItem(item); return item
    }
    @objc private func importImagePack() {
        guard !importingPack else { return }
        importingPack = true
        picker.hide(); monitor.reset()
        NSApp.activate(ignoringOtherApps: true)

        let panel = NSOpenPanel()
        panel.title = "Choose images for a pack"
        panel.message = "Choose up to 40 PNG, JPEG or GIF images you have permission to use."
        panel.allowedContentTypes = [.png, .jpeg, .gif]
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { importingPack = false; return }
        let urls = panel.urls
        let prompt = NSAlert()
        prompt.messageText = "Name your image pack"
        prompt.informativeText = "Static images become optimized PNGs. GIFs retain their original animation bytes. Originals stay unchanged."
        prompt.addButton(withTitle: "Import"); prompt.addButton(withTitle: "Cancel")
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        name.placeholderString = "e.g. My reactions"
        prompt.accessoryView = name
        prompt.window.initialFirstResponder = name
        guard prompt.runModal() == .alertFirstButtonReturn else { importingPack = false; return }

        let packName = name.stringValue
        let store = localPacks
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try store.importImages(urls, name: packName) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.importingPack = false
                switch result {
                case .success(let pack):
                    self.targetApp = nil
                    let alert = NSAlert()
                    alert.messageText = "Imported \(pack.items.count) images"
                    alert.informativeText = "\(pack.name) is available in My packs."
                    alert.addButton(withTitle: "OK")
                    alert.runModal()
                    self.picker.show(targetName: nil, startingCategory: "My packs")
                case .failure(let error):
                    let alert = NSAlert()
                    alert.messageText = "Couldn't import the pack"
                    alert.informativeText = error.localizedDescription
                    alert.addButton(withTitle: "OK"); alert.runModal()
                }
            }
        }
    }

    private func packMessage(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title; alert.informativeText = detail
        alert.addButton(withTitle: "OK"); alert.runModal()
    }

    /// Edits the selected local reaction; the asset is never modified by this dialog.
    private func editLocalItem(_ item: ContentItem) {
        guard LocalContentPackStore.isLocal(item), !importingPack else { NSSound.beep(); return }
        importingPack = true
        picker.hide(); monitor.reset()
        NSApp.activate(ignoringOtherApps: true)
        defer {
            importingPack = false
            targetApp = nil
            picker.show(targetName: nil, startingCategory: "My packs", selectedItemID: item.id)
        }

        let alert = NSAlert()
        alert.messageText = "Edit reaction"
        alert.informativeText = "\(item.category) · Changes affect search and display only. Aliases are for picker search, not inline shortcuts."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let form = FlippedView(frame: NSRect(x: 0, y: 0, width: 380, height: 350))
        func fieldLabel(_ title: String, y: CGFloat) {
            let label = NSTextField(labelWithString: title)
            label.frame = NSRect(x: 0, y: y, width: 380, height: 16)
            label.font = .systemFont(ofSize: 11, weight: .medium)
            form.addSubview(label)
        }
        func field(_ title: String, value: String, y: CGFloat) -> NSTextField {
            fieldLabel(title, y: y)
            let field = NSTextField(frame: NSRect(x: 0, y: y + 18, width: 380, height: 24))
            field.stringValue = value
            field.setAccessibilityLabel(title)
            form.addSubview(field)
            return field
        }
        func listField(_ title: String, values: [String], y: CGFloat) -> NSTextView {
            fieldLabel(title, y: y)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: y + 18, width: 380, height: 64))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let view = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
            view.font = .systemFont(ofSize: 12)
            view.isRichText = false
            view.isAutomaticQuoteSubstitutionEnabled = false
            view.isVerticallyResizable = true
            view.isHorizontallyResizable = false
            view.autoresizingMask = [.width]
            view.textContainer?.widthTracksTextView = true
            view.string = values.joined(separator: "\n")
            view.setAccessibilityLabel(title)
            scroll.documentView = view
            form.addSubview(scroll)
            return view
        }
        func terms(_ view: NSTextView) -> [String] {
            view.string.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        let name = field("Search name (up to 120 characters)", value: item.name, y: 0)
        let description = field("Display description (up to 300 characters)", value: item.description, y: 48)
        let altText = field("Accessibility text (up to 300 characters)", value: item.altText, y: 96)
        let aliases = listField("Search aliases — one per line (up to 32, 80 characters each)", values: item.aliases, y: 144)
        let tags = listField("Tags — one per line (up to 32, 80 characters each)",
            values: item.tags.filter { $0.lowercased() != item.category.lowercased() }, y: 234)
        alert.accessoryView = form
        alert.window.initialFirstResponder = name
        while alert.runModal() == .alertFirstButtonReturn {
            let metadata = LocalPackItemMetadata(name: name.stringValue, description: description.stringValue,
                aliases: terms(aliases), tags: terms(tags), altText: altText.stringValue)
            do {
                try localPacks.updateItem(item, metadata: metadata)
                return
            } catch LocalPackError.invalidItemMetadata(let field) {
                packMessage("Check \(field)", detail: "Use the limits shown in the editor. Names, description and accessibility text cannot be empty.")
            } catch {
                packMessage("Couldn't save the reaction", detail: error.localizedDescription)
                return
            }
        }
    }

    private func choosePackFolder(title: String, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title; panel.message = message
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    @objc private func managePacks() {
        guard !importingPack else { return }
        importingPack = true
        defer { importingPack = false }
        picker.hide(); monitor.reset()
        NSApp.activate(ignoringOtherApps: true)

        do {
            let packs = try localPacks.listPacks()
            guard !packs.isEmpty else {
                packMessage("No local packs yet", detail: "Choose Import Image Pack… to create one.")
                return
            }
            let alert = NSAlert()
            alert.messageText = "Manage local packs"
            alert.informativeText = "Select a pack. Rename keeps favorites and recents; export creates a portable folder."
            let selection = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 28), pullsDown: false)
            for pack in packs {
                selection.addItem(withTitle: "\(pack.name) (\(pack.items.count)) · \(pack.id.suffix(8))")
            }
            alert.accessoryView = selection
            alert.addButton(withTitle: "Rename…")
            alert.addButton(withTitle: "Export…")
            alert.addButton(withTitle: "Move to Trash…")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            let response = alert.runModal()
            guard packs.indices.contains(selection.indexOfSelectedItem) else { return }
            let pack = packs[selection.indexOfSelectedItem]
            switch response {
            case .alertFirstButtonReturn:
                let rename = NSAlert()
                rename.messageText = "Rename \(pack.name)"
                let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
                field.stringValue = pack.name; rename.accessoryView = field
                rename.addButton(withTitle: "Save"); rename.addButton(withTitle: "Cancel")
                rename.window.initialFirstResponder = field
                guard rename.runModal() == .alertFirstButtonReturn else { return }
                try localPacks.renamePack(pack.id, to: field.stringValue)
                picker.reloadCatalog()
            case .alertSecondButtonReturn:
                guard let parent = choosePackFolder(title: "Export \(pack.name)", message: "Select a destination folder. Existing files will not be replaced.") else { return }
                let exported = try localPacks.exportPack(pack.id, to: parent)
                packMessage("Pack exported", detail: "A portable folder was created at:\n\(exported.path)")
                NSWorkspace.shared.activateFileViewerSelecting([exported])
            case .alertThirdButtonReturn:
                let confirm = NSAlert()
                confirm.alertStyle = .warning
                confirm.messageText = "Move \(pack.name) to Trash?"
                confirm.informativeText = "This removes \(pack.items.count) imported copies from the library. Original images are untouched. Restore the folder from Trash or import an exported backup to recover favorites."
                confirm.addButton(withTitle: "Cancel")
                confirm.addButton(withTitle: "Move to Trash")
                guard confirm.runModal() == .alertSecondButtonReturn else { return }
                try localPacks.trashPack(pack.id)
                picker.reloadCatalog()
            default: return
            }
        } catch {
            packMessage("Couldn't manage the pack", detail: error.localizedDescription)
        }
    }

    private func presentRestoreReport(_ report: LocalPackRestoreReport) {
        let alert = NSAlert()
        alert.messageText = report.failures.isEmpty ? "Pack restore complete" : "Pack restore finished with issues"
        alert.informativeText = "\(report.restored.count) restored · \(report.restoredImageCount) images · \(report.skipped.count) already installed · \(report.failures.count) failed. Existing packs were not replaced."
        if !report.failures.isEmpty { alert.alertStyle = .warning }
        let details = report.restored.map { "Restored: \($0.name) (\($0.items.count) images)" }
            + report.skipped.map { "Skipped: \($0) — already installed" }
            + report.failures.map { "Failed: \($0.folder) — \($0.reason)" }
        if !details.isEmpty {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 180))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let view = NSTextView(frame: scroll.bounds)
            view.isEditable = false; view.isSelectable = true
            view.isVerticallyResizable = true; view.isHorizontallyResizable = false
            view.autoresizingMask = [.width]
            view.textContainer?.widthTracksTextView = true
            view.font = .systemFont(ofSize: 12)
            view.string = details.joined(separator: "\n")
            scroll.documentView = view
            alert.accessoryView = scroll
        }
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func restorePackFolder() {
        guard !importingPack else { return }
        importingPack = true
        picker.hide(); monitor.reset()
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Restore emoji packs"
        panel.message = "Choose one or more .popmojipack folders, or an unzipped collection folder containing packs. Existing packs will not be replaced."
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = true
        guard panel.runModal() == .OK else { importingPack = false; return }
        let folders = panel.urls
        let store = localPacks
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try store.restoreCollection(from: folders) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.importingPack = false
                switch result {
                case .success(let report):
                    self.presentRestoreReport(report)
                    if !report.restored.isEmpty {
                        self.targetApp = nil
                        self.picker.show(targetName: nil, startingCategory: "My packs")
                    }
                case .failure(let error):
                    self.packMessage("Couldn't restore the collection", detail: error.localizedDescription)
                }
            }
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openPickerMenu() { showPicker() }
    @objc private func toggleAutocomplete() { prefs.autocomplete.toggle(); monitor.reset() }
    @objc private func enableAccessibility() { Accessibility.openSettings() }
    @objc private func toggleExcluded(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        if prefs.excludedApps.contains(id) { prefs.excludedApps.removeAll { $0 == id } }
        else { prefs.excludedApps.append(id) }
        monitor.reset()
    }
    private func togglePicker() { if picker.panel.isVisible { picker.hide() } else { showPicker() } }
    private func showPicker() {
        guard !importingPack else { return }
        monitor.reset()
        let frontmost = NSWorkspace.shared.frontmostApplication
        targetApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        picker.show(targetName: targetApp?.localizedName)
    }
    /// Routes a picker selection through Unicode insertion or image copy, surfacing failures after hiding the picker.
    private func chooseFromPicker(_ item: ContentItem) {
        picker.hide()
        if item.kind != .unicodeEmoji, let text = item.textValue {
            guard Accessibility.trusted, let targetApp else {
                if Inserter.copy(text) { prefs.record(item) }
                else { showTextCopyFailure() }
                return
            }
            Inserter.insert(text, into: targetApp) { [weak self] success in
                if success { self?.prefs.record(item) }
                else { self?.showInsertionFailure() }
            }
            return
        }
        if item.kind != .unicodeEmoji {
            let adapter = MacOSImageInsertionAdapter(resolver: CompositeContentAssetResolver(local: localPacks))
            guard let targetApp else {
                do { try adapter.copy(item); prefs.record(item) }
                catch { showImageCopyFailure(error) }
                return
            }
            adapter.insert(item, into: targetApp) { [weak self] success in
                if success { self?.prefs.record(item) }
                else { self?.showImageCopyFailure() }
            }
            return
        }
        guard let emoji = library.byName[item.name] else { return }
        let rendered = emoji.rendered(tone: prefs.skinTone)
        guard Accessibility.trusted, let targetApp else {
            if Inserter.copy(rendered) { prefs.record(emoji) }
            else { showTextCopyFailure() }
            return
        }
        Inserter.insert(rendered, into: targetApp) { [weak self] success in
            if success { self?.prefs.record(emoji) }
            else { self?.showInsertionFailure() }
        }
    }
    private func showTextCopyFailure() {
        let alert = NSAlert(); alert.messageText = "The text couldn't be copied."
        alert.informativeText = "The clipboard did not accept the text. Open Popmoji and try again."
        alert.addButton(withTitle: "OK"); alert.runModal()
    }

    /// Explains image-copy failures even when choosing an item has already hidden the picker.
    private func showImageCopyFailure(_ error: Error? = nil) {
        let alert = NSAlert(); alert.messageText = "The image couldn't be copied."
        alert.informativeText = error?.localizedDescription
            ?? "The image could not be loaded or the clipboard did not accept it. Open Popmoji and try again."
        alert.addButton(withTitle: "OK"); alert.runModal()
    }

    private func commitInline(item: Emoji) {
        guard let query = monitor.tracker.query, let pid = monitor.targetPID,
              let app = NSRunningApplication(processIdentifier: pid) else { monitor.reset(); return }
        let element = monitor.targetElement
        monitor.reset()
        Inserter.insert(item.rendered(tone: prefs.skinTone), into: app, replacing: ":" + query, originalElement: element) { [weak self] success in
            if success { self?.prefs.record(item) }
            else { NSSound.beep() }
        }
    }
    private func showInsertionFailure() {
        let alert = NSAlert(); alert.messageText = "The text field changed."
        alert.informativeText = "Put your cursor in the conversation and open Popmoji again. You can also use ⌘C in the picker to copy an emoji."
        alert.addButton(withTitle: "OK"); alert.runModal()
    }
    @objc func showPreferences() {
        picker.hide(); monitor.reset()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 570),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Popmoji Preferences"; window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let root = ColorView(frame: NSRect(x: 0, y: 0, width: 540, height: 570), color: Palette.paper)
        window.contentView = root
        label("Make it yours.", NSRect(x: 27, y: 24, width: 480, height: 35), in: root, size: 25, weight: .bold)
        label("A little more expression. A lot less searching.", NSRect(x: 29, y: 65, width: 475, height: 25), in: root, size: 13, color: Palette.muted)
        accessLabel = label("", NSRect(x: 29, y: 111, width: 350, height: 24), in: root, size: 13, weight: .semibold)
        updateAccessLabel()
        let access = ActionButton("Open Settings →", frame: NSRect(x: 372, y: 105, width: 140, height: 30)) { Accessibility.openSettings() }
        access.contentTintColor = Palette.purple; root.addSubview(access)
        label("Accessibility lets Popmoji insert emoji into your other apps.", NSRect(x: 29, y: 142, width: 480, height: 23), in: root, size: 12, color: Palette.muted)
        let autocomplete = NSButton(checkboxWithTitle: "Suggest emoji when I type :shortcodes:", target: self, action: #selector(setAutocomplete(_:)))
        autocomplete.frame = NSRect(x: 26, y: 185, width: 480, height: 27); autocomplete.state = prefs.autocomplete ? .on : .off
        root.addSubview(autocomplete)
        let login = NSButton(checkboxWithTitle: "Open Popmoji when I log in", target: self, action: #selector(setLogin(_:)))
        login.frame = NSRect(x: 26, y: 220, width: 480, height: 27); login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        root.addSubview(login)
        label("PICKER SHORTCUT", NSRect(x: 29, y: 274, width: 170, height: 20), in: root, size: 10, weight: .bold, color: Palette.muted)
        label(hotKeyRegistered ? "⌃⌥Space   ·   Control + Option + Space" : "Shortcut unavailable. Use the menu bar to open Popmoji.",
              NSRect(x: 29, y: 301, width: 480, height: 24), in: root, size: 14, weight: .medium)
        label("YOUR SHORTCUTS", NSRect(x: 29, y: 348, width: 480, height: 20), in: root, size: 10, weight: .bold, color: Palette.muted)
        let summary = prefs.aliases.isEmpty ? "Right-click an emoji in the picker to give it a custom alias." : prefs.aliases.sorted { $0.key < $1.key }.map { ":\($0.key):  →  \(library.byName[$0.value]?.emoji ?? $0.value)" }.joined(separator: "    ")
        let aliases = label(summary, NSRect(x: 29, y: 376, width: 480, height: 45), in: root, size: 12)
        aliases.maximumNumberOfLines = 2; aliases.lineBreakMode = .byWordWrapping
        let manage = ActionButton("Manage aliases…", frame: NSRect(x: 22, y: 423, width: 160, height: 28)) { [weak self] in self?.manageAliases() }
        manage.alignment = .left; manage.contentTintColor = Palette.purple; root.addSubview(manage)
        let exclusions = ActionButton("Excluded apps (\(prefs.excludedApps.count))…", frame: NSRect(x: 288, y: 423, width: 224, height: 28)) { [weak self] in self?.manageExclusions() }
        exclusions.contentTintColor = Palette.purple; root.addSubview(exclusions)
        root.addSubview(ColorView(frame: NSRect(x: 29, y: 479, width: 480, height: 1), color: Palette.line))
        label("Local by design. No account. No network requests.", NSRect(x: 29, y: 499, width: 480, height: 21), in: root, size: 12, weight: .medium)
        label("Only your favorites, aliases, and emoji picks are saved.", NSRect(x: 29, y: 525, width: 480, height: 19), in: root, size: 11, color: Palette.muted)
        preferenceWindow?.close(); preferenceWindow = window
        window.center(); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
    }
    private func updateAccessLabel() {
        accessLabel?.stringValue = Accessibility.trusted ? (monitor.isRunning ? "●  Ready to insert everywhere" : "●  Accessibility enabled; reconnecting…") : "○  Accessibility is not enabled"
        accessLabel?.textColor = Accessibility.trusted ? Palette.purple : Palette.muted
    }
    @objc private func setAutocomplete(_ sender: NSButton) { prefs.autocomplete = sender.state == .on; monitor.reset() }
    @objc private func setLogin(_ sender: NSButton) {
        do {
            if sender.state == .on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            sender.state = SMAppService.mainApp.status == .enabled ? .on : .off
            let alert = NSAlert(); alert.messageText = "Login setting couldn't be changed"
            alert.informativeText = error.localizedDescription; alert.runModal()
        }
    }
    private func manageAliases() {
        let alert = NSAlert(); alert.messageText = "Your custom aliases"
        alert.informativeText = "Select an alias to remove it. Add aliases by right-clicking an emoji in the picker."
        alert.addButton(withTitle: "Remove Selected"); alert.addButton(withTitle: "Done")
        let dropdown = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 28))
        let keys = prefs.aliases.keys.sorted()
        dropdown.addItems(withTitles: keys.isEmpty ? ["No custom aliases yet"] : keys.map { ":\($0):  →  \(library.byName[prefs.aliases[$0] ?? ""]?.emoji ?? "")" })
        alert.accessoryView = dropdown; alert.buttons.first?.isEnabled = !keys.isEmpty
        if alert.runModal() == .alertFirstButtonReturn, keys.indices.contains(dropdown.indexOfSelectedItem) {
            prefs.aliases.removeValue(forKey: keys[dropdown.indexOfSelectedItem]); showPreferences()
        }
    }
    private func manageExclusions() {
        let alert = NSAlert(); alert.messageText = "Apps without autocomplete"
        alert.informativeText = "To exclude an app, switch to it, then choose Disable autocomplete in that app from Popmoji's menu bar icon. The floating picker remains available."
        alert.addButton(withTitle: "Enable Selected App"); alert.addButton(withTitle: "Done")
        let dropdown = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 28))
        dropdown.addItems(withTitles: prefs.excludedApps.isEmpty ? ["No excluded apps"] : prefs.excludedApps)
        alert.accessoryView = dropdown; alert.buttons.first?.isEnabled = !prefs.excludedApps.isEmpty
        if alert.runModal() == .alertFirstButtonReturn, prefs.excludedApps.indices.contains(dropdown.indexOfSelectedItem) {
            prefs.excludedApps.remove(at: dropdown.indexOfSelectedItem); showPreferences()
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop(); permissionTimer?.invalidate()
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
    }
}
