import SwiftUI
import UIKit
import XCTest
@testable import DesktopKit

/// Exercise the SwiftUI/UIViewRepresentable boundary: testing LinuxPopupLayer.hitTest
/// alone misses a hosting view that intercepts touches after the layer returns nil.
@MainActor
final class LinuxPopupLayerTests: XCTestCase {
    private struct Underlay: UIViewRepresentable {
        let button: UIButton

        func makeUIView(context: Context) -> UIButton { button }
        func updateUIView(_ uiView: UIButton, context: Context) {}
    }

    private func makeHost() -> (LinuxGUIBridge, UIWindow, UIButton) {
        let bridge = LinuxGUIBridge(host: PopupTestHost())
        let button = UIButton(type: .system)
        button.setTitle("Underlying desktop control", for: .normal)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        window.rootViewController = UIHostingController(rootView:
            ZStack {
                Underlay(button: button)
                LinuxPopupLayerHost(bridge: bridge)
            }.ignoresSafeArea()
        )
        window.makeKeyAndVisible()
        settle(window)
        return (bridge, window, button)
    }

    private func settle(_ window: UIWindow) {
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        window.layoutIfNeeded()
    }

    private func hit(_ window: UIWindow, in view: UIView, at point: CGPoint) -> UIView? {
        window.hitTest(view.convert(point, to: window), with: nil)
    }

    func testEmptyHostedPopupLayerPassesTouchesToDesktop() throws {
        let (bridge, window, button) = makeHost()
        defer { window.isHidden = true }
        let layer = try XCTUnwrap(bridge.popupLayer)
        XCTAssertFalse(bridge.hasPopups)
        XCTAssertTrue(layer.subviews.isEmpty)
        XCTAssertTrue(hit(window, in: button, at: CGPoint(x: button.bounds.midX, y: button.bounds.midY)) === button)
    }

    func testPopupReceivesTouchesAndLastRemovalRestoresDesktop() throws {
        let (bridge, window, button) = makeHost()
        defer { window.isHidden = true }
        let layer = try XCTUnwrap(bridge.popupLayer)
        let first = UIView(frame: CGRect(x: 20, y: 20, width: 80, height: 60))
        let second = UIView(frame: CGRect(x: 120, y: 20, width: 80, height: 60))
        layer.addSubview(first)
        layer.addSubview(second)
        settle(window)
        XCTAssertTrue(bridge.hasPopups)
        XCTAssertTrue(hit(window, in: first, at: CGPoint(x: 10, y: 10)) === first)

        first.removeFromSuperview()
        settle(window)
        XCTAssertTrue(bridge.hasPopups, "a submenu is still open")
        XCTAssertTrue(hit(window, in: second, at: CGPoint(x: 10, y: 10)) === second)

        second.removeFromSuperview()
        settle(window)
        XCTAssertFalse(bridge.hasPopups)
        XCTAssertTrue(hit(window, in: button, at: CGPoint(x: button.bounds.midX, y: button.bounds.midY)) === button)
    }

    func testPopupCanReopenAfterHostStopsHitTesting() throws {
        let (bridge, window, button) = makeHost()
        defer { window.isHidden = true }
        let layer = try XCTUnwrap(bridge.popupLayer)
        for _ in 0..<2 {
            let popup = UIView(frame: CGRect(x: 20, y: 20, width: 80, height: 60))
            layer.addSubview(popup)
            settle(window)
            XCTAssertTrue(bridge.popupLayer === layer, "the bridge's popup container stays mounted")
            XCTAssertTrue(bridge.hasPopups)
            XCTAssertTrue(hit(window, in: popup, at: CGPoint(x: 10, y: 10)) === popup)
            popup.removeFromSuperview()
            settle(window)
            XCTAssertFalse(bridge.hasPopups)
            XCTAssertTrue(hit(window, in: button, at: CGPoint(x: button.bounds.midX, y: button.bounds.midY)) === button)
        }
    }
}

@MainActor
private final class PopupTestHost: LinuxGraphicsHost {
    let hostName = "popup-test"
    let homeDirectory = "/root"
    var guestRootURL: URL? { nil }

    func run(_ command: String, cwd: String?, stdin: Data?) async -> CommandResult {
        CommandResult(stdout: "")
    }

    func stream(_ command: String, cwd: String?, onOutput: @escaping @MainActor (String) -> Void) async -> Int32 { 0 }

    func makeTerminalViewController(command: String?, cwd: String?) -> UIViewController { UIViewController() }
}
