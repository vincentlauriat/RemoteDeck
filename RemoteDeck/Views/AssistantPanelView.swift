import ClaudeKit
import RFBKit
import SwiftUI

/// Claude Assistant Panel (AppFlow › Claude Assistant Panel, DesignBrief): an inspector beside the
/// remote screen. Token counter top-right, transcript (prompts, progress notes, answers, actions with
/// Confirm/Skip), prompt field at the bottom. Typing in the field takes the keyboard from the remote
/// (the framebuffer view resigns first responder), so the panel's keys never reach the remote.
struct AssistantPanelView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.openSettings) private var openSettings
    @Bindable var model: AssistantModel
    @FocusState private var promptFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.isReady {
                transcript
                Divider()
                promptArea
            } else {
                notReady
            }
        }
        .onAppear {
            model.syncProvider()
            promptFocused = model.isReady
        }
        // Settings › Assistant: a new provider applies between conversations.
        .onChange(of: settings.assistantProvider) { model.syncProvider() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label(settings.t(model.provider == .claude ? "assistant_title" : "assistant_title_apple"),
                  systemImage: model.provider == .claude ? "sparkles" : "laptopcomputer")
                .font(.headline)
                .foregroundStyle(.purple)
            Spacer()
            if model.provider == .claude {
                Text(settings.t("assistant_tokens", model.usage.total.formatted()))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .help(settings.t("assistant_tokens_help") + "\n" + usageDetail)
            } else {
                // Apple reports no tokens: none are shown or counted.
                Text(settings.t("assistant_on_device"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .help(settings.t("assistant_on_device_help"))
            }
            Button { model.clear() } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .disabled(model.phase.isBusy || model.entries.isEmpty)
            .help(settings.t("assistant_clear"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var usageDetail: String {
        let usage = model.usage
        return [("usage_input", usage.inputTokens), ("usage_cache_read", usage.cacheReadInputTokens),
                ("usage_cache_write", usage.cacheCreationInputTokens), ("usage_output", usage.outputTokens)]
            .map { "\(settings.t($0.0)) \($0.1.formatted())" }
            .joined(separator: " · ")
    }

    /// AppFlow › Empty and blocked states: "No Anthropic API key", or the Apple model unavailable.
    private var notReady: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: model.provider == .claude ? "key" : "laptopcomputer")
                .font(.largeTitle).foregroundStyle(.secondary)
            Text(AssistantCopy.message(model.engine.notReadyReason ?? .noAPIKey, settings.t))
                .multilineTextAlignment(.center)
            Button(settings.t("assistant_open_settings")) { openSettings() }
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if model.entries.isEmpty {
                        Text(settings.t("assistant_empty"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.entries) { entry in
                        row(entry).id(entry.id)
                    }
                    phaseRow.id("phase")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.entries) { proxy.scrollTo("phase", anchor: .bottom) }
            .onChange(of: model.phase) { proxy.scrollTo("phase", anchor: .bottom) }
        }
    }

    @ViewBuilder
    private func row(_ entry: AssistantModel.Entry) -> some View {
        switch entry.content {
        case .prompt(let text):
            Text(text)
                .font(.body.weight(.semibold))
                .textSelection(.enabled)
                .padding(.top, 4)
        case .progress(let text):
            Label(text, systemImage: "ellipsis.bubble")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .answer(let text):
            Text(text)
                .textSelection(.enabled)
        case .action(let item):
            actionRow(item)
        }
    }

    private func actionRow(_ item: AssistantModel.ActionItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: AssistantCopy.symbol(item))
                    .foregroundStyle(item.status == .awaiting ? Color.purple : .secondary)
                Text(AssistantCopy.describe(item, settings.t))
                    .font(.callout)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                statusBadge(item.status)
            }
            if case .type(let text)? = item.action {
                if AssistantModel.typeTextNeedsReveal(text) {
                    TypedTextBlock(text: text, item: item, model: model)
                }
                if DisplayText.hasHiddenScalars(text) {
                    Label(settings.t("action_type_invisible"), systemImage: "eye.trianglebadge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            if item.status == .awaiting {
                if model.awaitingID == item.toolUseID, model.awaitingNeedsReveal, !model.awaitingRevealed {
                    Text(settings.t("action_type_reveal_first")).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(settings.t("assistant_confirm")) {
                        model.confirm(item.toolUseID, isKeyRepeat: Self.currentEventIsKeyRepeat)
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .disabled(!model.confirmArmed || model.awaitingID != item.toolUseID)
                    Button(settings.t("assistant_skip")) { model.skip(item.toolUseID) }
                }
                .controlSize(.small)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(item.status == .awaiting ? Color.purple.opacity(0.12) : Color.secondary.opacity(0.08)))
    }

    /// A held ⌘Return repeats: only its first key-down may confirm. (`isARepeat` may only be read on
    /// key events.)
    private static var currentEventIsKeyRepeat: Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        return event.isARepeat
    }

    @ViewBuilder
    private func statusBadge(_ status: AssistantModel.ActionItem.Status) -> some View {
        switch status {
        case .queued, .awaiting:
            EmptyView()
        case .running:
            ProgressView().controlSize(.mini)
        case .done, .automatic:
            Image(systemName: "checkmark").foregroundStyle(.green).help(settings.t("action_status_done"))
        case .skipped:
            Text(settings.t("action_status_skipped")).font(.caption).foregroundStyle(.secondary)
        case .notExecuted:
            Text(settings.t("action_status_not_executed")).font(.caption).foregroundStyle(.secondary)
        case .cancelled:
            Text(settings.t("action_status_cancelled")).font(.caption).foregroundStyle(.secondary)
        case .failed(let reason):
            Text(settings.t("action_status_failed")).font(.caption).foregroundStyle(.red).help(reason)
        }
    }

    @ViewBuilder
    private var phaseRow: some View {
        switch model.phase {
        case .idle, .done:
            EmptyView()
        case .sending:
            activity(model.provider == .claude ? "assistant_looking" : "assistant_looking_apple")
        case .confirming:
            activity("assistant_waiting")
        case .running:
            activity("assistant_running")
        case .stopping:
            activity("assistant_stopping")
        case .paused:
            VStack(alignment: .leading, spacing: 6) {
                Label(settings.t("assistant_paused", AssistantModel.maxStepsWithoutAction), systemImage: "pause.circle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                HStack {
                    Button(settings.t("assistant_continue")) { model.continueAfterPause() }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                    Button(settings.t("assistant_stop"), role: .cancel) { model.stop() }
                }
                .controlSize(.small)
            }
        case .stopped:
            Text(settings.t("assistant_stopped")).font(.callout).foregroundStyle(.secondary)
        case .cutOff:
            Text(settings.t("assistant_cut_off")).font(.callout).foregroundStyle(.orange)
        case .refused(_, let explanation):
            VStack(alignment: .leading, spacing: 4) {
                Label(settings.t("assistant_refused"), systemImage: "hand.raised")
                    .foregroundStyle(.orange)
                if let explanation { Text(explanation).font(.caption).foregroundStyle(.secondary) }
            }
            .font(.callout)
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 6) {
                Label(AssistantCopy.message(failure, settings.t), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                if !failure.isPermanent {
                    Button(settings.t("assistant_retry")) { model.retry() }
                        .controlSize(.small)
                }
            }
        }
    }

    /// DesignBrief › Loading: pulsing purple dot for Claude.
    private func activity(_ key: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.fill")
                .font(.system(size: 8))
                .foregroundStyle(.purple)
                .symbolEffect(.pulse, options: .repeating)
            Text(settings.t(key)).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var promptArea: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextField(settings.t("assistant_prompt_placeholder"), text: $model.prompt, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .focused($promptFocused)
                .onSubmit { model.ask() }
                .disabled(model.phase.isBusy)
            HStack {
                if !model.sessionConnected {
                    Text(settings.t("assistant_not_connected")).font(.caption).foregroundStyle(.secondary)
                } else if model.trimmedPrompt.count > AssistantModel.maxPromptLength {
                    Text(settings.t("assistant_prompt_too_long")).font(.caption).foregroundStyle(.red)
                }
                Spacer()
                if model.phase.isBusy {
                    Button(settings.t("assistant_stop"), role: .cancel) { model.stop() }
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button(settings.t("assistant_ask")) { model.ask() }
                        .disabled(!model.canAsk)
                }
            }
            .controlSize(.small)
        }
        .padding(12)
    }
}

/// A long or multi-line `type` text (T5.3 M2): closed at first, the whole text once opened, every
/// invisible scalar visible (⏎ ⇥ `\u{…}`). Opening it is what arms Confirm (`AssistantModel.reveal`).
private struct TypedTextBlock: View {
    @Environment(AppSettings.self) private var settings
    let text: String
    let item: AssistantModel.ActionItem
    let model: AssistantModel
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                isOpen.toggle()
                if isOpen { model.reveal(item.toolUseID) }
            } label: {
                Label(isOpen ? settings.t("action_type_hide") : settings.t("action_type_show", text.unicodeScalars.count),
                      systemImage: isOpen ? "chevron.down" : "chevron.right")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            if isOpen {
                ScrollView {
                    Text(DisplayText.revealingInvisibles(text))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.1)))
            }
        }
        // Opened while it was still queued: it counts once it is the proposal.
        .onChange(of: model.awaitingID, initial: true) {
            if isOpen { model.reveal(item.toolUseID) }
        }
    }
}
