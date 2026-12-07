import Foundation
import ClaudeKit
import RFBKit

/// UI copy of the Claude Assistant: the models expose reasons, the views word them.
enum AssistantCopy {
    static func message(_ failure: AssistantFailure, _ t: (String) -> String) -> String {
        func with(_ key: String, _ value: String) -> String { t(key).replacingOccurrences(of: "%@", with: value) }
        switch failure {
        case .noAPIKey: return t("assistant_no_key")
        case .disconnected: return t("assistant_disconnected")
        case .appleUnavailable(let reason): return t(appleStatusKey(reason))
        case .appleGeneration(let message): return with("assistant_error_apple", message)
        case .api(let error):
            switch error {
            case .authentication: return t("assistant_error_auth")
            case .billing: return t("assistant_error_billing")
            case .permission: return t("assistant_error_permission")
            case .notFound: return t("assistant_error_not_found")
            case .requestTooLarge: return t("assistant_error_too_large")
            case .rateLimited: return t("assistant_error_rate_limited")
            case .overloaded: return t("assistant_error_overloaded")
            case .server(let status): return with("assistant_error_server", String(status))
            case .network(let reason): return with("assistant_error_network", reason)
            case .invalidRequest(let message): return with("assistant_error_invalid", message)
            case .unexpectedResponse: return t("assistant_error_unexpected")
            case .http(let status, _): return with("assistant_error_http", String(status))
            case .cancelled: return t("assistant_stopped")
            }
        }
    }

    /// Settings › Assistant and the panel's blocked state.
    static func appleStatusKey(_ reason: AppleModelUnavailability?) -> String {
        switch reason {
        case nil: "apple_status_ready"
        case .deviceNotEligible?: "apple_status_device_not_eligible"
        case .appleIntelligenceOff?: "apple_status_intelligence_off"
        case .modelNotReady?: "apple_status_model_not_ready"
        case .requiresNewerOS(let major)?: major <= 26 ? "apple_status_requires_macos_26" : "apple_status_requires_newer_os"
        }
    }

    /// Settings › Assistant with Apple chosen: "Screens: …" and "Terminals: …".
    @MainActor static func appleStatusLines(_ status: AppleModelStatus, _ t: (String) -> String) -> [String] {
        [t("apple_status_screens").replacingOccurrences(of: "%@", with: t(appleStatusKey(status.unavailability))),
         t("apple_status_terminals").replacingOccurrences(of: "%@", with: t(appleStatusKey(status.terminalUnavailability)))]
    }

    static func point(_ location: PointerLocation) -> String { "(\(location.x), \(location.y))" }

    /// DesignBrief: "Click at (412, 230)" — remote pixels.
    static func describe(_ item: AssistantModel.ActionItem, _ t: (String) -> String) -> String {
        func with(_ key: String, _ value: String) -> String { t(key).replacingOccurrences(of: "%@", with: value) }
        func at(_ index: Int) -> String { item.targets.indices.contains(index) ? point(item.targets[index]) : t("action_at_cursor") }
        func modifiers(_ text: String) -> String { text.isEmpty ? "" : " " + with("action_with", text) }
        guard let action = item.action else {
            // An Apple label that was not found: the label, never a point.
            if let label = item.label { return with("action_label", DisplayText.serverString(label)) }
            return item.name
        }
        let described = describeAction(action, item, t)
        // Apple: the visible text the point was resolved from (OCR), shown before Confirm.
        guard let label = item.label, !item.targets.isEmpty else { return described }
        return described + " " + with("action_on_label", DisplayText.serverString(label))
    }

    private static func describeAction(_ action: ComputerAction, _ item: AssistantModel.ActionItem,
                                       _ t: (String) -> String) -> String {
        func with(_ key: String, _ value: String) -> String { t(key).replacingOccurrences(of: "%@", with: value) }
        func at(_ index: Int) -> String { item.targets.indices.contains(index) ? point(item.targets[index]) : t("action_at_cursor") }
        func modifiers(_ text: String) -> String { text.isEmpty ? "" : " " + with("action_with", text) }
        switch action {
        case .screenshot: return t("action_screenshot")
        case .zoom: return t("action_zoom")
        case .cursorPosition: return t("action_cursor")
        case .click(let button, let count, _, let held):
            let key = switch (button, count) {
            case (.right, _): "action_right_click"
            case (.middle, _): "action_middle_click"
            case (_, 2): "action_double_click"
            case (_, 3...): "action_triple_click"
            default: "action_click"
            }
            return with(key, at(0)) + modifiers(held)
        case .drag(_, _, let held):
            return with("action_drag", "\(at(0)) → \(at(1))") + modifiers(held)
        case .mouseMove:
            return with("action_move", at(0))
        case .scroll(let direction, let amount, _, let held):
            let words = t("scroll_\(direction.rawValue)") + " ×\(amount) " + at(0)
            return with("action_scroll", words) + modifiers(held)
        case .type(let text):
            // T5.3 M2: never truncated. A long or multi-line text is in the block under the row
            // (`TypedTextBlock`); a short one is shown whole here, invisible scalars made visible.
            if AssistantModel.typeTextNeedsReveal(text) {
                return t("action_type_long").replacingOccurrences(of: "%d", with: String(text.unicodeScalars.count))
            }
            return with("action_type", DisplayText.revealingInvisibles(text))
        case .key(let text, let count):
            // Claude-controlled: escaped and bounded like a server string (T5.3).
            let keys = DisplayText.serverString(text)
            return with("action_key", count > 1 ? "\(keys) ×\(count)" : keys)
        case .holdKey(let text, let seconds):
            return with("action_hold_key", "\(DisplayText.serverString(text)) (\(seconds.formatted()) s)")
        case .wait(let seconds):
            return with("action_wait", seconds.formatted())
        }
    }

    static func symbol(_ item: AssistantModel.ActionItem) -> String {
        switch item.action {
        case .screenshot?, .zoom?: "camera.viewfinder"
        case .click?, .drag?, .mouseMove?, .cursorPosition?: "cursorarrow.click"
        case .scroll?: "scroll"
        case .type?, .key?, .holdKey?: "keyboard"
        case .wait?: "hourglass"
        case nil: "questionmark.circle"
        }
    }
}
