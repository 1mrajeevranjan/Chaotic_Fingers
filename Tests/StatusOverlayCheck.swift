// Run after building the Debug app. This displays the overlay without blocking input.
// products=build/dd/Build/Products/Debug
// swiftc -I "$products" -L "$products" -lChaoticFingersCore -target "$(uname -m)-apple-macosx14.0" Theme/AppTheme.swift Views/StatusOverlayView.swift Tests/StatusOverlayCheck.swift -o build/check-overlay && build/check-overlay
import AppKit
import ChaoticFingersCore

@main
struct StatusOverlayCheck {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let panel = BlockingStatusPanel()
        func checkFrame(keyWidthMM: Double?) {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.55))
            let screen = panel.screen!.frame
            assert(abs(panel.frame.midY - (screen.minY + screen.height * 0.2)) <= 1)
            assert(panel.isVisible && panel.ignoresMouseEvents)

            // Check the rendered content. The transparent panel stays full width while morphing.
            let view = panel.contentView!
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            let display = panel.screen!.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID
            let widthMM = CGDisplayScreenSize(display).width
            for left in [true, false] {
                let pixels = (0..<(image.pixelsWide / 4)).filter { i in
                    let x = left ? i : image.pixelsWide - i - 1
                    return (image.colorAt(x: x, y: image.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.9
                }
                assert(pixels.isEmpty == (keyWidthMM == nil))
                if let keyWidthMM, widthMM >= 200 {
                    // Include the black gap surrounding the face, allowing for pixel rounding.
                    let expected = (keyWidthMM + 0.88) * Double(image.pixelsWide) / widthMM
                    assert(abs(Double(pixels.count) - expected) < 3, "Unexpected key width")
                }
            }
            let midX = image.pixelsWide / 2
            assert(stride(from: midX - 40, through: midX + 40, by: 5).contains { x in
                (0..<image.pixelsHigh).contains { y in
                    (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
                }
            }, "Missing status message")
        }
        for (mode, width) in [(BlockingMode.keyboard, 40.18), (.trackpad, 16.47), (.both, 21.21)] {
            panel.show(mode, blocked: true)
            checkFrame(keyWidthMM: width)
            let surface = panel.contentView
            panel.show(mode, blocked: false)
            checkFrame(keyWidthMM: nil)
            assert(panel.contentView === surface)
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.1))
        assert(!panel.isVisible)
        print("Overlay checks passed for all three modes")
    }
}
