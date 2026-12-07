import AppKit

/// Menu bar (tray) status item. Its commands are the launcher's app menu
/// (`LauncherModel.appMenuSections`), rebuilt each time the menu opens.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private weak var model: LauncherModel?

    func install(model: LauncherModel) {
        self.model = model
        guard model.config.showTrayIcon else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = BrandGlyph.menuBarImage()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func refresh(model: LauncherModel) {
        if model.config.showTrayIcon && statusItem == nil {
            install(model: model)
        } else if !model.config.showTrayIcon, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    /// Unread assistant responses show as a small dot next to the spark —
    /// no extra menu bar icon.
    func updateBadge(unread: Int) {
        statusItem?.button?.title = unread > 0 ? " •" : ""
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let model else { return }
        let version = NSMenuItem(title: "HeyCast v\(LauncherModel.appVersion)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)

        let toggle = NSMenuItem(title: "Toggle View", action: #selector(toggleView), keyEquivalent: "space")
        toggle.keyEquivalentModifierMask = [.option]
        toggle.target = self
        menu.addItem(toggle)

        for (index, section) in model.appMenuSections.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for action in section { menu.addItem(menuItem(for: action)) }
        }
    }

    private func menuItem(for action: ItemAction) -> NSMenuItem {
        let item = NSMenuItem(title: action.title, action: nil, keyEquivalent: action.shortcut?.key ?? "")
        item.keyEquivalentModifierMask = action.shortcut?.modifiers ?? []
        if !action.children.isEmpty {
            let submenu = NSMenu()
            action.children.forEach { submenu.addItem(menuItem(for: $0)) }
            item.submenu = submenu
        } else {
            item.action = #selector(performAction(_:))
            item.target = self
            item.representedObject = ActionBox(action)
        }
        return item
    }

    @objc private func toggleView() { model?.toggle() }

    @objc private func performAction(_ sender: NSMenuItem) {
        guard let model, let box = sender.representedObject as? ActionBox else { return }
        model.perform(box.action, on: LauncherModel.appMenuItem)
    }

    private final class ActionBox {
        let action: ItemAction
        init(_ action: ItemAction) { self.action = action }
    }
}
