import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The window buttons in full screen. macOS moves its own to a strip over the tabs, which is kept out of sight,
/// so these stand there instead, in line with the tabs.
struct FullScreenButtons: View {
    let model: AppModel
    let toggleSidebar: () -> Void
    @State private var isHovered = false

    /// Where the row of tabs has room for them, also when macOS did not say where its own were.
    static let usualPlaces = [14, 37, 60].map { CGRect(x: $0, y: 19, width: 14, height: 14) }

    /// As far apart as macOS had them, but halfway down the row, which is 52 high.
    static func places(for model: AppModel) -> [CGRect] {
        guard model.buttonPlaces.count == 3 else { return usualPlaces }
        return model.buttonPlaces.map { CGRect(x: $0.minX, y: 26 - $0.width / 2, width: $0.width, height: $0.width) }
    }

    var body: some View {
        let places = Self.places(for: model)
        ZStack(alignment: .topLeading) {
            // One area for the three, so the signs in them show together.
            ZStack(alignment: .topLeading) {
                light(model.isMain ? "Quit Tern (⌘Q)" : "Close this window", "xmark", Color(red: 1, green: 0.37, blue: 0.34), in: places[0]) {
                    if model.isMain { NSApp.terminate(nil) } else { model.workspace?.close(model) }
                }
                // macOS cannot minimize a window that fills the screen.
                light("Not available in full screen", "minus", nil, in: places[1]) {}
                    .disabled(true)
                light("Leave full screen (⌃⌘F)", "arrow.down.right.and.arrow.up.left", Color(red: 0.16, green: 0.78, blue: 0.25), in: places[2]) {
                    model.window?.toggleFullScreen(nil)
                }
            }
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .padding(.leading, places[0].minX)
            .padding(.top, places[0].minY)
            if model.isMain {
                IconButton(title: "Show or hide the sidebar (⌃⌘S)", symbol: "sidebar.left", size: 28, symbolSize: 14, weight: .regular, action: toggleSidebar)
                    .padding(.leading, places[2].maxX + 12)
                    .padding(.top, max(0, places[2].midY - 14))
            }
        }
    }

    /// Without a color it is gray. The others keep theirs: nothing else is on the screen to be in front.
    private func light(_ title: String, _ symbol: String, _ color: Color?, in place: CGRect, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(color ?? Paint.tertiary)
                .overlay { Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
                .overlay {
                    if isHovered, color != nil {
                        Image(systemName: symbol).font(.system(size: place.height * 0.55, weight: .bold)).foregroundStyle(.black.opacity(0.55))
                    }
                }
                .frame(width: place.width, height: place.height)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .padding(.leading, place.minX - Self.places(for: model)[0].minX)
    }
}

/// Tells when the menu bar slides in over a full-screen window, and when it goes again.
enum MenuBarWatch {
    static let changed = Notification.Name("TernMenuBarChanged")
    private(set) static var isShown = false
    private static var isWatching = false

    /// AppKit has no word for this; the older Carbon events do.
    static func start() {
        guard !isWatching else { return }
        isWatching = true
        let kinds = [kEventMenuBarShown, kEventMenuBarHidden].map { EventTypeSpec(eventClass: OSType(kEventClassMenu), eventKind: UInt32($0)) }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            let isShown = GetEventKind(event) == UInt32(kEventMenuBarShown)
            MainActor.assumeIsolated { MenuBarWatch.report(isShown) }
            return OSStatus(eventNotHandledErr)
        }, kinds.count, kinds, nil, nil)
    }

    static func report(_ isShown: Bool) {
        self.isShown = isShown
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// How much of the window the menu bar lies over. Nothing on a screen with a notch, where the window starts below it.
    static func overlap(with window: NSWindow) -> CGFloat {
        guard isShown, let screen = window.screen, NSMouseInRect(NSEvent.mouseLocation, screen.frame, false) else { return 0 }
        let height = max(NSApp.mainMenu?.menuBarHeight ?? 0, screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        return min(height, max(0, window.frame.maxY - (screen.frame.maxY - height)))
    }
}
