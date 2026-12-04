import SwiftUI
import AppKit

/// Assistant inbox: conversations you've started and the responses that
/// landed while the launcher was hidden. Type in the search bar and press
/// Enter to start a new conversation with the default agent; pick a row to
/// read it (marks it viewed) and use the reply box to keep asking.
struct AssistantPageView: View {
    @ObservedObject var model: LauncherModel
    @FocusState private var replyFocused: Bool
    /// Conversation list collapsed so one conversation gets the full width.
    @AppStorage("assistantListHidden") private var listHidden = false

    private var messages: [AssistantMessage] { model.assistantMessages }

    private var selected: AssistantMessage? { model.selectedAssistantMessage }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                // Click shows/hides the conversation list; dragging still
                // moves the panel — PanelDragHandle (AppKit) tracks the
                // pointer in screen coordinates (see its doc comment).
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(listHidden
                                     ? AnyShapeStyle(Color.accentColor)
                                     : AnyShapeStyle(model.theme.textColor.alpha(0.4)))
                    .frame(width: 44, height: 16)
                    .overlay(PanelDragHandle {
                        withAnimation(.easeOut(duration: 0.15)) { listHidden.toggle() }
                    })
                    .help(listHidden ? "Show conversations (drag to move the panel)"
                                     : "Hide conversations (drag to move the panel)")
                Spacer()
                pinButton
            }
            .padding(.horizontal, 12)

            HStack(spacing: 0) {
                if !listHidden {
                    VStack(spacing: 2) {
                        if messages.isEmpty {
                            Text("Ask an agent — type a question and press Enter.\nConfigure agents in Settings → Assistant.")
                                .font(model.theme.font(.body))
                                .foregroundStyle(model.theme.textColor.alpha(0.5))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollViewReader { proxy in
                                ScrollView {
                                    LazyVStack(spacing: 2) {
                                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                                            AssistantRow(model: model, message: message,
                                                         isSelected: index == model.selectedIndex)
                                                .id(message.id)
                                                .onTapGesture {
                                                    model.selectedIndex = index
                                                    model.openAssistantMessage(message)
                                                }
                                        }
                                    }
                                }
                                .onChange(of: model.selectedIndex) { newIndex in
                                    guard messages.indices.contains(newIndex) else { return }
                                    withAnimation(.easeOut(duration: 0.1)) {
                                        proxy.scrollTo(messages[newIndex].id, anchor: .center)
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: 280)
                    .transition(.move(edge: .leading).combined(with: .opacity))

                    Divider()
                        .overlay(model.theme.textColor.alpha(0.15))
                }

                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
        }
    }

    /// Pin: keep the panel on screen when focus moves to another app, so a
    /// pending response can be watched while working elsewhere.
    private var pinButton: some View {
        Button {
            model.assistantPinned.toggle()
        } label: {
            Image(systemName: model.assistantPinned ? "pin.fill" : "pin")
                .font(.system(size: 12))
                .foregroundStyle(model.assistantPinned
                                 ? AnyShapeStyle(Color.accentColor)
                                 : AnyShapeStyle(model.theme.textColor.alpha(0.45)))
        }
        .buttonStyle(.plain)
        .help(model.assistantPinned
              ? "Pinned — stays on screen when you switch apps (click to unpin)"
              : "Pin — keep the panel open when you switch apps")
    }


    @ViewBuilder
    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = selected {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(message.history.enumerated()), id: \.offset) { index, turn in
                                userBubble(message: message, request: turn.request, showImage: index == 0)
                                agentBubble(message: message) {
                                    MarkdownView(text: turn.response, theme: model.theme)
                                        .textSelection(.enabled)
                                }
                            }
                            userBubble(message: message, request: message.request,
                                       showImage: message.history.isEmpty)
                            agentBubble(message: message) {
                                latestResponse(message)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(.vertical, 4)
                    }
                    // Keep the newest turn in view: on open, on each
                    // follow-up, and while the answer streams in.
                    .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: message.id) { _ in
                        model.assistantReply = ""
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onChange(of: message.history.count) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: message.response) { _ in
                        if message.status == .pending { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .onChange(of: message.status) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
                }
                replyBox(message)
                HStack {
                    if message.status == .done,
                       let response = message.response, !response.isEmpty {
                        Button {
                            ClipboardService.copy(text: response)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.plain)
                        .help("Copy response")
                    }
                    if message.status == .failed {
                        Button {
                            model.retryAssistantMessage(message)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .help("Retry")
                    }
                    Button {
                        model.deleteAssistantMessage(message)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain)
                    .help("Delete conversation")
                    Spacer()
                    if message.isUnread {
                        Text("new")
                            .font(model.theme.font(.footnoteEmphasized))
                            .foregroundStyle(model.theme.textColor.alpha(0.5))
                    }
                }
            } else {
                Spacer()
            }
        }
        .padding(.leading, listHidden ? 0 : 10)
        .onChange(of: replyFocused) { model.assistantReplyFocused = $0 }
        .onDisappear { model.assistantReplyFocused = false }
    }

    /// Your side of a turn: a compact accent-tinted bubble on the right,
    /// sized to its text, like a chat app.
    private func userBubble(message: AssistantMessage, request: String, showImage: Bool) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 64)
            VStack(alignment: .trailing, spacing: 6) {
                // The screenshot goes with the conversation's first question.
                if showImage, let image = model.assistantImage(for: message) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(model.theme.textColor.alpha(0.15), lineWidth: 1)
                        )
                        .help("Screenshot attached to this request")
                }
                Text(request)
                    .font(model.theme.font(.body))
                    .foregroundStyle(model.theme.textColor)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor.opacity(model.theme.isDark ? 0.35 : 0.18))
                    )
            }
        }
    }

    /// The agent's side of a turn: a wide card on the left, headed by the
    /// agent's name.
    private func agentBubble<Answer: View>(message: AssistantMessage,
                                           @ViewBuilder answer: () -> Answer) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label(message.agent, systemImage: "sparkles")
                    .font(model.theme.font(.footnoteEmphasized))
                    .foregroundStyle(model.theme.textColor.alpha(0.5))
                answer()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(model.theme.textColor.alpha(model.theme.isDark ? 0.07 : 0.045))
            )
            Spacer(minLength: 32)
        }
    }

    /// The newest turn's answer: streaming, failed or done.
    @ViewBuilder
    private func latestResponse(_ message: AssistantMessage) -> some View {
        switch message.status {
        case .pending:
            VStack(alignment: .leading, spacing: 8) {
                if let partial = message.response, !partial.isEmpty {
                    // Live-typed response while streaming.
                    MarkdownView(text: partial, theme: model.theme)
                }
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.6)
                    Text("Waiting for \(message.agent)…")
                        .font(model.theme.font(.callout))
                        .foregroundStyle(model.theme.textColor.alpha(0.5))
                }
            }
        case .failed:
            VStack(alignment: .leading, spacing: 6) {
                Text(message.error ?? "Request failed")
                    .font(model.theme.font(.body))
                    .foregroundStyle(.red.opacity(0.8))
                if let detail = message.errorDetail, !detail.isEmpty {
                    DisclosureGroup("Details") {
                        Text(detail)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(model.theme.textColor.alpha(0.6))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(model.theme.font(.footnote))
                    .foregroundStyle(model.theme.textColor.alpha(0.6))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .done:
            if let note = message.error, !note.isEmpty {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(note)
                }
                .font(model.theme.font(.subheadline))
                .foregroundStyle(.orange.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            MarkdownView(text: message.response ?? "", theme: model.theme)
                .textSelection(.enabled)
        }
    }

    /// Follow-up input: Enter sends to the same agent with the conversation
    /// so far (⌥↵ for a new line). Waits while an answer is still coming.
    private func replyBox(_ message: AssistantMessage) -> some View {
        let waiting = message.status == .pending
        let canSend = !waiting && !model.assistantReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let placeholder = waiting ? "Waiting for \(message.agent)…"
            : message.status == .failed ? "Ask again…" : "Reply to \(message.agent)…"
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(alignment: .bottom, spacing: 6) {
            TextField("", text: $model.assistantReply,
                      prompt: Text(placeholder).foregroundColor(model.theme.textColor.alpha(0.45)),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .font(model.theme.font(.body))
                .foregroundStyle(model.theme.textColor)
                .focused($replyFocused)
            Button {
                model.submitAssistantReply()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(canSend
                                     ? AnyShapeStyle(Color.accentColor)
                                     : AnyShapeStyle(model.theme.textColor.alpha(0.25)))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("Send (↵)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        // Theme backgrounds are near-transparent white in light mode, so tint
        // with the text color instead and outline it — visible on any theme.
        .background(shape.fill(model.theme.textColor.alpha(model.theme.isDark ? 0.08 : 0.05)))
        .overlay(
            shape.strokeBorder(replyFocused ? Color.accentColor.opacity(0.8)
                                            : model.theme.textColor.alpha(0.22),
                               lineWidth: replyFocused ? 1.5 : 1)
        )
        .animation(.easeOut(duration: 0.12), value: replyFocused)
        .contentShape(Rectangle())
        .onTapGesture { replyFocused = true }
    }
}

private struct AssistantRow: View {
    @ObservedObject var model: LauncherModel
    let message: AssistantMessage
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: statusIcon)
                .font(model.theme.font(.callout))
                .foregroundStyle(message.status == .failed ? Color.red.opacity(0.85) : model.theme.textColor.alpha(0.8))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(message.title)
                    .font(model.theme.font(.body))
                    .foregroundStyle(model.theme.textColor)
                    .lineLimit(1)
                Text(message.history.isEmpty ? message.agent
                     : "\(message.agent) · \(message.history.count + 1) messages")
                    .font(model.theme.font(.footnote))
                    .foregroundStyle(model.theme.textColor.alpha(0.45))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            // Hover swaps the unread dot for a quick-delete button.
            if hovering {
                Button {
                    model.deleteAssistantMessage(message)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(model.theme.textColor.alpha(0.55))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Delete")
            } else if message.isUnread {
                // Unread failures get a red dot so they don't read as answers.
                Circle()
                    .fill(message.status == .failed ? Color.red : Color.accentColor)
                    .frame(width: 7, height: 7)
                    .help(message.status == .failed ? "Failed — not viewed yet" : "Unread")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? model.theme.focusedRow : model.theme.unfocusedRow.alpha(0.001))
        )
        .onHover { hovering = $0 }
    }

    private var statusIcon: String {
        switch message.status {
        case .pending: return "clock"
        case .failed: return "exclamationmark.triangle"
        case .done: return "sparkles"
        }
    }
}

/// Drag handle that moves its window. Plain AppKit on purpose: it takes the
/// mouse-down itself (also as the first click while the panel isn't key, e.g.
/// pinned behind another app) and runs its own tracking loop, positioning the
/// window from screen coordinates — unaffected by the window moving under
/// the pointer, unlike view-local drag translations.
/// A click without movement calls `onClick` instead.
struct PanelDragHandle: NSViewRepresentable {
    var onClick: () -> Void = {}

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) { view.onClick = onClick }

    final class HandleView: NSView {
        var onClick: () -> Void = {}

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let startMouse = NSEvent.mouseLocation
            let startOrigin = window.frame.origin
            let panel = window as? LauncherPanel
            panel?.isUserDragging = true
            NSCursor.closedHand.push()
            defer {
                NSCursor.pop()
                panel?.isUserDragging = false
            }
            var moved = false
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let mouse = NSEvent.mouseLocation
                // A few points of jitter still counts as a click.
                if !moved, hypot(mouse.x - startMouse.x, mouse.y - startMouse.y) < 3 {
                    if next.type == .leftMouseUp { break }
                    continue
                }
                moved = true
                window.setFrameOrigin(NSPoint(x: startOrigin.x + mouse.x - startMouse.x,
                                              y: startOrigin.y + mouse.y - startMouse.y))
                if next.type == .leftMouseUp { break }
            }
            if !moved { onClick() }
        }
    }
}
