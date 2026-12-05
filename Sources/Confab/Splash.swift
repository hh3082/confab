import SwiftUI
import AppKit

/// The first-run splash: the app icon, the name, the author, the version, the copyright,
/// trademark and license lines, and Continue (which leads into setup). A small window of its
/// own, centered over the project window.
@MainActor enum Splash {
    private static var window: NSWindow?
    static let title = "Welcome to Confab"

    static func show(over parent: NSWindow?, onContinue: @escaping () -> Void) {
        guard window == nil else { return }
        let host = NSHostingController(rootView: SplashView(onContinue: {
            Splash.close()
            onContinue()
        }))
        let w = NSWindow(contentViewController: host)
        w.title = title
        w.styleMask = [.titled, .fullSizeContentView]
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true }
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.layoutIfNeeded()
        if let parent {
            let p = parent.frame, s = w.frame.size
            w.setFrameOrigin(NSPoint(x: p.midX - s.width / 2, y: p.midY - s.height / 2))
        } else {
            w.center()
        }
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    static func close() {
        window?.close()
        window = nil
    }
}

struct SplashView: View {
    var onContinue: () -> Void

    private var version: String? {
        guard let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return nil }
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        return "Version \(v)" + (b.map { " (\($0))" } ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("Confab™")
                .font(.system(size: 26, weight: .semibold, design: .serif))
                .foregroundStyle(Theme.ink1)
                .padding(.top, 8)
            Text("Harsha Honnappa")
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink2)
                .padding(.top, 4)
            if let version {
                Text(version)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink3)
                    .padding(.top, 3)
            }
            VStack(spacing: 3) {
                Text("© 2026 Harsha Honnappa. Confab is a trademark of Harsha Honnappa.")
                Text("Licensed under the Apache License, Version 2.0.")
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.ink2)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 18)
            HStack(spacing: 10) {
                Button("View License") { openLicense() }
                Button("Continue") { onContinue() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .padding(.top, 20)
        }
        .padding(.horizontal, 32)
        .padding(.top, 34)
        .padding(.bottom, 26)
        .frame(width: 460)
        .background(Theme.paperBG)
        .tint(Theme.accent)
    }

    /// The license bundled with the app; the Apache page when running unbundled.
    private func openLicense() {
        if let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt") {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: "https://www.apache.org/licenses/LICENSE-2.0") {
            NSWorkspace.shared.open(url)
        }
    }
}
