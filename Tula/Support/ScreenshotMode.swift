import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// Launch arguments that put Tula in a known state for screenshots, as
/// `Scripts/screenshots.sh` passes them. Without `-ScreenshotMode YES` none
/// of them does anything.
///
///     -ScreenshotMode YES                demo data whatever the settings say;
///                                        no Keychain, no iCloud, no demo dot
///     -ScreenshotRoute "report:Cash Flow"   the screen to open, in the form
///                                        TULA_ROUTE takes (see RootView)
///     -ScreenshotAmend YES               a cancelled document opens amended,
///                                        as an unsaved draft
///     -ScreenshotNow 2026-01-13T09:41:00    the time "Updated" stamps show
///     -ScreenshotWindow 1180x760         (macOS) the window's size, in points
///     -ScreenshotAppearance dark         (macOS) light | dark, whatever the
///                                        system's
///
/// Each is a launch argument, so it lasts for that run only and is never
/// saved: the argument domain sits above the app's own settings.
enum ScreenshotMode {
    private static var defaults: UserDefaults { .standard }

    static var isOn: Bool { defaults.bool(forKey: "ScreenshotMode") }

    /// The screen to open, as `TULA_ROUTE` spells it.
    static var route: String? { isOn ? defaults.string(forKey: "ScreenshotRoute") : nil }

    /// Whether a cancelled document opens as its amendment.
    static var amends: Bool { isOn && defaults.bool(forKey: "ScreenshotAmend") }

    /// The time shown wherever the app says when it last updated: a local
    /// time with no zone, so it reads the same in every time zone.
    static var now: Date? {
        guard isOn, let text = defaults.string(forKey: "ScreenshotNow") else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [
            .withFullDate, .withTime, .withDashSeparatorInDate, .withColonSeparatorInTime,
        ]
        formatter.timeZone = .current
        return formatter.date(from: text)
    }

    /// Called once, as the app starts.
    @MainActor
    static func start() {
        guard isOn else { return }
        #if os(macOS)
            switch defaults.string(forKey: "ScreenshotAppearance") {
            case "dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
            default: break
            }
        #endif
    }

    #if os(macOS)
        /// The window size the screenshot wants, from `-ScreenshotWindow WxH`.
        static var windowSize: CGSize? {
            guard isOn, let text = defaults.string(forKey: "ScreenshotWindow") else { return nil }
            let parts = text.lowercased().split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2 else { return nil }
            return CGSize(width: parts[0], height: parts[1])
        }
    #endif
}

extension View {
    /// Sizes and places the window for a screenshot, and brings the app to
    /// the front so the window draws as the active one. Nothing otherwise.
    @ViewBuilder
    func screenshotWindow() -> some View {
        #if os(macOS)
            if let size = ScreenshotMode.windowSize {
                background(ScreenshotWindowSizer(size: size))
            } else {
                self
            }
        #else
            self
        #endif
    }
}

#if os(macOS)
    private struct ScreenshotWindowSizer: NSViewRepresentable {
        let size: CGSize

        func makeNSView(context: Context) -> NSView { SizingView(size: size) }
        func updateNSView(_ nsView: NSView, context: Context) {}

        final class SizingView: NSView {
            let size: CGSize

            init(size: CGSize) {
                self.size = size
                super.init(frame: .zero)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError() }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let window else { return }
                // After SwiftUI has given the window its own size.
                DispatchQueue.main.async { [size] in
                    let visible = window.screen?.visibleFrame ?? .zero
                    window.isRestorable = false
                    window.setFrame(
                        NSRect(
                            x: visible.minX + 40, y: visible.maxY - size.height - 40,
                            width: size.width, height: size.height),
                        display: true)
                    NSApp.activate()
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }
    }
#endif
