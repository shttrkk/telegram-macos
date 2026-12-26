import AppWiring
import InputDataUI
import LoomCompiler
import LoomCore
import LoomNavigation
import LoomUI
import PlatformServices
import XCTest

private final class PictureLayer: SimpleLayer, PlatformVideoSurface {
    func setAspectFill(_ fill: Bool) { contentsGravity = fill ? .resizeAspectFill : .resizeAspect }
    func show(_ frame: PlatformVideoFrame) { contents = "picture" }
    func clear() { contents = nil }
}

final class CallCameraWiringTests: XCTestCase {
    func testTheCallSettingsShowTheCameraUntilThePageCloses() throws {
        let previous = Platform.current, devices = HeadlessCaptureDevices()
        var send: ((PlatformCameraEvent) -> Void)?, closed = 0
        devices.cameras = [HeadlessMicrophoneInput(uniqueID: "front")]
        Platform.install(Platform.headless(capturePermissions: HeadlessCapturePermissions(statuses: [.video: .granted]), captureDevices: devices, cameraSession: { _, permissions in
            PlatformCameraStream(permissions: permissions) {
                send = $0
                return PlatformBlockObservation { closed += 1 }
            }
        }))
        Platform.makeCameraSurface = { PictureLayer() }
        defer {
            Platform.makeCameraSurface = nil
            Platform.install(previous)
        }

        AppHooks.install { nil }
        let layers = try XCTUnwrap(LoomScreenConfiguration.layerSources["callCamera"]), window = LoomViewWindow(size: CGSize(width: 200, height: 100))
        var shown: SimpleLayer?
        var page: LoomView? = LoomView(document: try LoomCompiler.compile("Media(\"camera:front\").frame(width: 200, height: 100)"), frame: CGRect(x: 0, y: 0, width: 200, height: 100), layers: { element in
            let hosted = layers(element)
            shown = (hosted as? LoomLayerProvider)?.nativeContent as? SimpleLayer
            return hosted
        }, trust: .app)
        page?.updateNow()
        XCTAssertTrue(send == nil && shown?.bounds.size == CGSize(width: 200, height: 100) && shown?.contentsGravity == .resizeAspectFill)
        window.root.addSubview(try XCTUnwrap(page))
        window.isKeyWindow = false
        let frame = try XCTUnwrap(PlatformVideoFrame(width: 2, height: 2, planes: [16, 235, 16, 235, 128, 128]))
        for (step, (minimized, stops)) in [(false, 0), (true, 1), (false, 1)].enumerated() {
            window.isMiniaturized = minimized
            send?(.frame(frame, timestampNanoseconds: Int64(step + 1)))
            XCTAssertTrue(closed == stops && (shown?.contents != nil) == !minimized)
        }
        page?.removeFromSuperview()
        (shown, page) = (nil, nil)
        XCTAssertEqual(closed, 2)
    }
}
