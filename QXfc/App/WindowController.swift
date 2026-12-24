import AppKit
import SwiftUI

/// 管理主視窗的大小與層級。
///
/// 只開主面板時是精簡的小視窗；開編輯面板時往下長、開側邊面板時往右長，左上角固定不動。
/// 左欄的寬度另外記住，視窗寬度一律由「左欄寬度 + 側邊面板寬度」算出來，不會因為反覆開關而越變越寬。
@MainActor
final class WindowController {
    private static let leftWidthKey = "window.leftWidth"
    private static let originXKey = "window.left"
    private static let topKey = "window.top"

    private(set) weak var window: NSWindow?
    private let defaults = AppEnvironment.defaults
    private var leftWidth: CGFloat
    private var edit = false
    private var side = false
    /// 正在由程式調整大小，這段期間的尺寸變化不算使用者的調整。
    private var isApplying = false
    private var observers: [NSObjectProtocol] = []

    init() {
        let stored = defaults.double(forKey: WindowController.leftWidthKey)
        leftWidth = stored >= Double(Layout.minLeftWidth) ? CGFloat(stored) : Layout.defaultLeftWidth
    }

    func attach(_ window: NSWindow, edit: Bool, side: Bool, alwaysOnTop: Bool) {
        guard self.window !== window else { return }
        self.window = window
        self.edit = edit
        self.side = side
        window.level = alwaysOnTop ? .floating : .normal
        window.tabbingMode = .disallowed

        // 視窗的位置與大小由這裡自己記（場景已關閉系統的視窗還原），先擺回上次的位置再套用大小。
        restorePosition()
        apply()
        // SwiftUI 在視窗剛建立時還會調整一次大小，等它做完再校正，之後才開始記錄使用者的調整。
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                self.apply()
                self.observe(window)
            }
        }
    }

    private func observe(_ window: NSWindow) {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.userResized()
                    self?.savePosition()
                }
            },
            center.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.savePosition() }
            },
        ]
    }

    private func savePosition() {
        guard !isApplying, let window else { return }
        defaults.set(Double(window.frame.minX), forKey: WindowController.originXKey)
        defaults.set(Double(window.frame.maxY), forKey: WindowController.topKey)
    }

    private func restorePosition() {
        guard let window,
              defaults.object(forKey: WindowController.originXKey) != nil,
              defaults.object(forKey: WindowController.topKey) != nil
        else { return }
        let left = CGFloat(defaults.double(forKey: WindowController.originXKey))
        let top = CGFloat(defaults.double(forKey: WindowController.topKey))
        var frame = window.frame
        frame.origin = CGPoint(x: left, y: top - frame.height)
        // 上次所在的螢幕已經不在時（例如拔掉外接螢幕），就留在系統給的預設位置。
        let titleBar = CGRect(x: left, y: top - 40, width: frame.width, height: 40)
        guard NSScreen.screens.contains(where: { $0.visibleFrame.intersects(titleBar) }) else { return }
        isApplying = true
        window.setFrame(frame, display: false)
        isApplying = false
    }

    func setAlwaysOnTop(_ enabled: Bool) {
        window?.level = enabled ? .floating : .normal
    }

    /// 面板組合改變時調整視窗大小。
    func update(edit: Bool, side: Bool) {
        self.edit = edit
        self.side = side
        apply()
    }

    private var sideExtra: CGFloat { side ? Layout.sideWidth + 1 : 0 }

    private func userResized() {
        guard !isApplying, let window else { return }
        let width = window.contentLayoutRect.width - sideExtra
        guard width >= Layout.minLeftWidth, abs(width - leftWidth) > 0.5 else { return }
        leftWidth = width
        defaults.set(Double(width), forKey: WindowController.leftWidthKey)
    }

    private func apply() {
        guard let window else { return }
        let content = window.contentLayoutRect.size
        let width = leftWidth + sideExtra
        let height: CGFloat = (!edit && !side)
            ? Layout.compactHeight
            : max(Layout.minContentHeight(edit: edit, side: side), content.height)
        let deltaWidth = width - content.width
        let deltaHeight = height - content.height
        guard abs(deltaWidth) > 0.5 || abs(deltaHeight) > 0.5 else { return }

        var frame = window.frame
        frame.size.width += deltaWidth
        frame.size.height += deltaHeight
        frame.origin.y -= deltaHeight
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            // 長大後超出螢幕時往回推，仍然放不下就縮到螢幕可用的範圍。
            frame.size.width = min(frame.size.width, visible.width)
            frame.size.height = min(frame.size.height, visible.height)
            if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width }
            if frame.minX < visible.minX { frame.origin.x = visible.minX }
            if frame.minY < visible.minY { frame.origin.y = visible.minY }
            if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height }
        }
        isApplying = true
        window.setFrame(frame, display: true, animate: false)
        isApplying = false
    }
}

/// 取得 SwiftUI 內容所在的 `NSWindow`。
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AccessorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AccessorView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
