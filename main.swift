// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 chamgeu
import AppKit
import ApplicationServices
import ServiceManagement

// Match accessibility elements to actual on-screen windows. Window titles and
// frames can be identical on different Spaces. Fail closed if the bridge is absent.
private typealias GetWindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
private let getWindowID = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
    .map { unsafeBitCast($0, to: GetWindowID.self) }

private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

private struct SavedWindow {
    let app: NSRunningApplication
    let element: AXUIElement
    let id: CGWindowID
    let order: Int

    var minimized: Bool? {
        attribute(element, kAXMinimizedAttribute) as? Bool
    }

    func setMinimized(_ value: Bool) -> Bool {
        guard !app.isTerminated else { return false }
        var current = kCGNullWindowID
        guard getWindowID?(element, &current) == .success, current == id else { return false }
        return AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString,
                                            value ? kCFBooleanTrue : kCFBooleanFalse) == .success
    }
}

private final class DesktopController {
    static let shared = DesktopController()
    private var saved: [SavedWindow] = []
    private var previous: NSRunningApplication?
    private var busy = false
    private var nextClick = 0.0

    func toggle() {
        guard !busy, ProcessInfo.processInfo.systemUptime >= nextClick else { return }
        busy = true
        defer {
            busy = false
            nextClick = ProcessInfo.processInfo.systemUptime + 0.35
        }
        guard AXIsProcessTrusted() else {
            let alert = NSAlert()
            alert.messageText = "손쉬운 사용 권한이 필요합니다"
            alert.informativeText = "창을 최소화하고 복원하려면 시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용에서 CornerDesktop을 켜세요. 목록에 없으면 +로 응용 프로그램의 CornerDesktop을 추가하세요."
            alert.addButton(withTitle: "설정 열기")
            alert.addButton(withTitle: "취소")
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        guard getWindowID != nil else {
            let alert = NSAlert()
            alert.messageText = "이 macOS 버전에서 창 번호를 확인할 수 없습니다."
            alert.runModal()
            return
        }
        saved.removeAll { $0.app.isTerminated || $0.minimized == false }
        if !saved.isEmpty {
            restore()
            return
        }
        minimizeVisibleWindows()
    }

    private func minimizeVisibleWindows() {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return }
        previous = NSWorkspace.shared.frontmostApplication
        var visible: [pid_t: [CGWindowID: Int]] = [:]
        for (index, row) in rows.enumerated() {
            guard (row[kCGWindowLayer as String] as? Int) == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            visible[pid, default: [:]][id] = index
        }

        var candidates: [SavedWindow] = []
        for (pid, order) in visible {
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app != NSRunningApplication.current, app.activationPolicy == .regular,
                  !app.isHidden, app.bundleIdentifier?.lowercased() != "ca.brawer.ubar" else { continue }
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.4)
            guard let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for element in windows {
                var id = kCGNullWindowID
                guard getWindowID?(element, &id) == .success, let index = order[id] else { continue }
                AXUIElementSetMessagingTimeout(element, 0.4)
                guard attribute(element, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                      attribute(element, "AXFullScreen") as? Bool != true,
                      attribute(element, kAXMinimizeButtonAttribute) != nil else { continue }
                candidates.append(SavedWindow(app: app, element: element, id: id, order: index))
            }
        }

        // Snapshot first, then minimize from back to front to avoid focus churn.
        for window in candidates.sorted(by: { $0.order > $1.order }) {
            if window.minimized == false && window.setMinimized(true) {
                saved.append(window)
            }
        }
    }

    func restore() {
        guard !saved.isEmpty else { return }
        var front: SavedWindow?
        var retry: [SavedWindow] = []
        for window in saved where !window.app.isTerminated {
            guard window.minimized == true else { continue }
            if window.setMinimized(false) {
                if window.app == previous && !window.app.isHidden { front = window }
            } else if window.minimized == true {
                retry.append(window)
            }
        }
        saved = retry
        if let window = front {
            window.app.activate()
            AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        }
        if saved.isEmpty { previous = nil }
    }
}

final class CornerClickableView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        // macOS WindowServer는 완전 투명(alpha < 0.05) 픽셀의 클릭을 뒤 창으로 통과시키므로
        // 육안으로는 보이지 않는 최소 불투명도(0.06)를 채워 클릭을 100% 감지합니다.
        NSColor(white: 0.0, alpha: 0.06).setFill()
        dirtyRect.fill()
    }

    override func mouseDown(with event: NSEvent) {
        DesktopController.shared.toggle()
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: "바탕화면 보기 / 복귀",
            action: #selector(handleToggleDesktop),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(
            title: "로그인 시 자동 실행",
            action: #selector(handleToggleLoginItem),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "CornerDesktop 종료",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func handleToggleDesktop() {
        DesktopController.shared.toggle()
    }

    @objc private func handleToggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSSound.beep()
        }
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}

final class CornerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        return frameRect
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // uBar 작업표시줄 높이(44pt) 전체를 덮는 우측 끝 세로 버튼 영역 (가로 8pt × 세로 44pt)
    private let cornerWidth: CGFloat = 8.0
    private let cornerHeight: CGFloat = 44.0
    private var panels: [CornerPanel] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 중복 실행 방지: 이미 실행 중인 이전 인스턴스가 있으면 종료
        if let bundleID = Bundle.main.bundleIdentifier {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            where app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                app.terminate()
            }
        }

        NSApp.setActivationPolicy(.accessory)
        rebuildCornerPanels()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        DesktopController.shared.restore()
    }

    @objc private func screenParametersDidChange() {
        rebuildCornerPanels()
    }

    private func rebuildCornerPanels() {
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()

        for screen in NSScreen.screens {
            let rect = NSRect(
                x: screen.frame.maxX - cornerWidth,
                y: screen.frame.minY,
                width: cornerWidth,
                height: cornerHeight
            )

            let panel = CornerPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = false
            panel.acceptsMouseMovedEvents = false
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
            panel.collectionBehavior = [
                .canJoinAllSpaces,
                .fullScreenAuxiliary,
                .stationary,
                .ignoresCycle
            ]

            let contentView = CornerClickableView(frame: NSRect(origin: .zero, size: rect.size))
            panel.contentView = contentView
            panel.setFrame(rect, display: true)
            panel.orderFrontRegardless()

            panels.append(panel)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
