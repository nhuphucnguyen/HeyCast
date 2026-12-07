import SwiftUI
import AppKit

/// Root SwiftUI view hosted in the launcher panel: search field, results /
/// emoji grid / clipboard page, and the footer bar.
struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.top, 10)
                .padding(.horizontal, 14)

            if model.pendingImage != nil {
                attachedImageChip
                    .padding(.top, 6)
                    .padding(.horizontal, 14)
            }

            content
                .padding(.top, 6)

            footer
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Scrim over the glass/vibrancy material so text keeps its
            // contrast whatever is behind the panel; fully opaque when
            // Reduce Transparency is on.
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(reduceTransparency && model.theme.customBackgroundHex == nil
                      ? Color(nsColor: .windowBackgroundColor)
                      : model.theme.backgroundColor)
        }
        .environment(\.heycastTheme, model.theme)
        .onReceive(model.$panelIsVisible) { visible in
            searchFocused = visible
        }
    }

    /// Pending image pasted with ⌘V — sent with the next agent question.
    private var attachedImageChip: some View {
        HStack(spacing: 8) {
            if let data = model.pendingImage, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            Text("Image attached — sent with your question")
                .font(model.theme.font(.subheadline))
                .foregroundStyle(model.theme.secondaryText)
            Spacer(minLength: 0)
            Button {
                model.clearPendingImage()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(model.theme.tertiaryText)
            }
            .buttonStyle(.plain)
            .help("Remove attached image")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(model.theme.fill)
        )
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: pageIcon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(model.theme.secondaryText)
                .font(.system(size: 15))
            // Drawn placeholder: the plain NSTextField one is ≈25% label (and
            // ignores a prompt color), unreadable on glass.
            TextField("", text: $model.query)
                .accessibilityLabel(model.searchPlaceholder)
                .overlay(alignment: .leading) {
                    if model.query.isEmpty {
                        Text(model.searchPlaceholder)
                            .font(Font(model.theme.uiFont(size: 19)))
                            .foregroundStyle(model.theme.placeholderText)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .focused($searchFocused)
                .textFieldStyle(.plain)
                .font(Font(model.theme.uiFont(size: 19)))
                .foregroundStyle(model.theme.textColor)
                .onSubmit { model.handleMainSubmit() }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(model.theme.tertiaryText)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(model.theme.fill)
        )
    }

    private var pageIcon: String {
        switch model.page {
        case .main: return "magnifyingglass"
        case .clipboard: return "clipboard"
        case .extension: return model.extensionPage?.symbolName ?? "square.grid.3x3"
        case .assistant: return "sparkles"
        case .uninstall: return "trash"
        }
    }

    private var content: some View {
        pageContent
            .overlay(alignment: model.actionPanelSource == .appMenu ? .bottomLeading : .bottomTrailing) {
                if model.actionPanelOpen {
                    ActionPanelView(model: model)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)
                }
            }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch model.page {
        case .main: resultList
        case .extension:
            if let page = model.extensionPage {
                if let custom = page.pageView(model: model) {
                    custom
                } else {
                    switch page.content.layout {
                    case .list: ListPageView(model: model, content: page.content)
                    case .grid: GridPageView(model: model, content: page.content)
                    }
                }
            }
        case .clipboard: ClipboardPageView(model: model)
        case .assistant: AssistantPageView(model: model)
        case .uninstall: UninstallPageView(model: model)
        }
    }

    private var resultList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(model.results.enumerated()), id: \.element.id) { index, item in
                        ResultRow(model: model, item: item, index: index)
                            .id(item.id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, LauncherModel.listBottomInset)
            }
            .onChange(of: model.selectedIndex) { _ in
                guard model.results.indices.contains(model.selectedIndex) else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(model.results[model.selectedIndex].id, anchor: .center)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            AppMenuButton(model: model)
            Text(model.footerText)
                .font(model.theme.font(.callout))
                .foregroundStyle(model.theme.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            if model.supportsItemActions, let item = model.selectedItem, item.hasActions,
               let primary = item.actions.first {
                FooterActionButton(theme: model.theme, title: primary.title, keys: ["↵"]) {
                    model.openResult(item)
                }
                FooterActionButton(theme: model.theme, title: "Actions", keys: ["⌘", "K"]) {
                    model.toggleActionPanel()
                }
            } else {
                Text(pageLabel)
                    .font(model.theme.font(.callout))
                    .foregroundStyle(model.theme.secondaryText)
                    .lineLimit(1)
            }
        }
        .frame(height: LauncherModel.footerHeight - 4)
        .padding(.vertical, 2)
        .overlay(alignment: .top) {
            Rectangle().fill(model.theme.separator).frame(height: 1).offset(y: -3)
        }
    }

    private var pageLabel: String {
        switch model.page {
        case .main: return "HeyCast"
        case .clipboard: return "Clipboard"
        case .extension: return model.extensionPage?.title ?? ""
        case .assistant: return "Assistant"
        case .uninstall: return model.uninstallTarget.map { "Uninstall \($0.name)" } ?? "Uninstall"
        }
    }
}

// MARK: - footer controls

/// Bottom-left button that opens HeyCast's own menu (the same commands as
/// the menu bar icon) in the action panel.
struct AppMenuButton: View {
    @ObservedObject var model: LauncherModel
    @State private var hovering = false

    private var isOpen: Bool { model.actionPanelOpen && model.actionPanelSource == .appMenu }

    var body: some View {
        Button {
            model.toggleAppMenu()
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(model.theme.secondaryText)
                .frame(width: 22, height: 22)
                .background(Circle().fill(isOpen ? model.theme.focusedRow
                                          : hovering ? model.theme.hoverRow : model.theme.fill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("HeyCast menu")
        .accessibilityLabel("HeyCast menu")
    }
}

/// "Open Application ↵" / "Actions ⌘K" in the footer: a label with keycaps
/// that also runs the action on click.
struct FooterActionButton: View {
    let theme: Theme
    let title: String
    let keys: [String]
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(theme.font(.callout))
                    .foregroundStyle(theme.textColor)
                    .lineLimit(1)
                    .padding(.trailing, 2)
                ForEach(keys, id: \.self) { Keycap(theme: theme, key: $0) }
            }
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? theme.hoverRow : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct Keycap: View {
    let theme: Theme
    let key: String

    var body: some View {
        Text(key)
            .font(theme.font(.subheadline))
            .foregroundStyle(theme.secondaryText)
            .frame(minWidth: 16, minHeight: 16)
            .padding(.horizontal, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(theme.fill))
    }
}

// MARK: - result rows

struct ResultRow: View {
    @ObservedObject var model: LauncherModel
    let item: ResultItem
    let index: Int

    @State private var hovering = false

    private var isSelected: Bool { model.selectedIndex == index }

    var body: some View {
        HStack(spacing: 10) {
            iconView
                .frame(width: 28, height: 28)
            Text(item.title)
                .font(Font(model.theme.uiFont(size: 15)))
                .foregroundStyle(model.theme.textColor)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(item.subtitle)
                .font(model.theme.font(.callout))
                .foregroundStyle(model.theme.secondaryText)
                .lineLimit(1)
            favoriteButton
        }
        .padding(.horizontal, 10)
        .frame(height: LauncherModel.rowHeight - 2)
        .background(RowHighlight(theme: model.theme, selected: isSelected, hovering: hovering))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .onTapGesture {
            model.selectedIndex = index
            model.openResult(item)
        }
        .overlay(RightClickCatcher {
            model.selectedIndex = index
            model.openActionPanel()
        })
    }

    @ViewBuilder
    private var iconView: some View {
        switch item.icon {
        case .app(let image):
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: 26, height: 26)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 15))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(model.theme.textColor)
                .frame(width: 26, height: 26)
        case .emoji(let text):
            Text(text)
                .font(.system(size: 20))
                .frame(width: 26, height: 26)
        case .none:
            Color.clear.frame(width: 26, height: 26)
        }
    }

    private var favoriteButton: some View {
        Group {
            if item.searchName != nil {
                Button {
                    model.toggleFavorite(item)
                } label: {
                    Text("♥")
                        .font(.system(size: 14))
                        .foregroundStyle(item.favorite ? model.theme.textColor : model.theme.tertiaryText)
                }
                .buttonStyle(.plain)
                .highPriorityGesture(TapGesture().onEnded {
                    model.toggleFavorite(item)
                })
            }
        }
        .frame(width: 18)
    }
}

// Claims only right/⌃-clicks so left clicks and hover still reach the row.
struct RightClickCatcher: NSViewRepresentable {
    let onRightClick: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onRightClick = onRightClick
    }

    final class CatcherView: NSView {
        var onRightClick: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let isRight = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return isRight ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) { onRightClick?() }

        override func mouseDown(with event: NSEvent) { onRightClick?() }
    }
}

struct ActionPanelView: View {
    @ObservedObject var model: LauncherModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = model.actionPanelTitle {
                Text(title)
                    .font(model.theme.font(.subheadlineEmphasized))
                    .foregroundStyle(model.theme.secondaryText)
                    .padding(.horizontal, 8)
                    .frame(height: LauncherModel.actionPanelHeaderHeight, alignment: .top)
            }
            ForEach(Array(model.actionPanelActions.enumerated()), id: \.offset) { index, action in
                row(action, isPrimary: index == 0 && model.actionPanelTitle == nil,
                    selected: index == model.actionPanelIndex)
                    .contentShape(Rectangle())
                    .onTapGesture { model.performActionPanelAction(at: index) }
                    .onHover { if $0 { model.actionPanelIndex = index } }
            }
        }
        .padding(8)
        .frame(width: 280)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                                         : AnyShapeStyle(.regularMaterial))
                .shadow(color: Color(nsColor: .shadowColor).opacity(0.25), radius: 12, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(model.theme.separator)
        )
    }

    private func row(_ action: ItemAction, isPrimary: Bool, selected: Bool) -> some View {
        let tint = action.style == .destructive ? Color(nsColor: .systemRed) : model.theme.textColor
        return HStack(spacing: 8) {
            Image(systemName: action.symbolName ?? "circle")
                .font(.system(size: 12))
                .symbolRenderingMode(.hierarchical)
                .frame(width: 18)
                .foregroundStyle(tint)
            Text(action.title)
                .font(model.theme.font(.body))
                .foregroundStyle(tint)
                .lineLimit(1)
            Spacer(minLength: 8)
            if !action.children.isEmpty {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(model.theme.secondaryText)
            } else if let shortcut = action.shortcut {
                Text(shortcut.displayString)
                    .font(model.theme.font(.subheadline))
                    .foregroundStyle(model.theme.secondaryText)
            } else if isPrimary {
                Text("↵")
                    .font(model.theme.font(.subheadline))
                    .foregroundStyle(model.theme.secondaryText)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: LauncherModel.actionPanelRowHeight)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? model.theme.focusedRow : Color.clear)
        )
    }
}

/// Selection / hover background shared by the list rows. Under Increase
/// Contrast the selected row also gets an outline.
struct RowHighlight: View {
    let theme: Theme
    let selected: Bool
    var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        shape
            .fill(selected ? theme.focusedRow : hovering ? theme.hoverRow : Color.clear)
            .overlay {
                if selected && contrast == .increased {
                    shape.strokeBorder(theme.textColor.opacity(0.6), lineWidth: 1)
                }
            }
    }
}

// MARK: - theme environment

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.standard
}

extension EnvironmentValues {
    var heycastTheme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}
