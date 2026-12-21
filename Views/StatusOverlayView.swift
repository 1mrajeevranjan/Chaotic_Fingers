import SwiftUI
import ChaoticFingersCore

/// Remains visible over other apps without taking focus or accepting clicks.
final class BlockingStatusPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        canHide = false
        animationBehavior = .none
        isReleasedWhenClosed = false
    }

    func show(_ mode: BlockingMode, blocked: Bool) {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }

        let bounds = screen.frame
        let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        let widthMM = display.map { CGDisplayScreenSize($0).width } ?? 0
        // Keep physical size across display scaling. Reserve room for the message on narrow screens.
        let pointsPerMM = min(widthMM > 0 ? bounds.width / widthMM : 5, bounds.width / 200)
        let status = StatusOverlayView(mode: mode, blocked: blocked, screenWidth: bounds.width,
                                       mm: pointsPerMM) { [weak self] in
            self?.orderOut(nil)
        }
        // Keep the same glass surface alive as the shortcut disappears.
        if isVisible, let view = contentView as? NSHostingView<StatusOverlayView> {
            view.rootView = status
        } else {
            contentView = NSHostingView(rootView: status)
        }
        guard let size = contentView?.fittingSize else { return }
        let origin = NSPoint(x: bounds.minX,
                             y: (bounds.minY + bounds.height * 0.2 - size.height / 2).rounded())
        setFrame(NSRect(origin: origin, size: size), display: true)
        orderFrontRegardless()
    }
}

private struct StatusOverlayView: View {
    let mode: BlockingMode
    let blocked: Bool
    let screenWidth: CGFloat
    let mm: CGFloat
    let dismiss: () -> Void
    private let dismissAt = ContinuousClock.now + .milliseconds(2500)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var appeared = false
    @Namespace private var glass

    private var title: String { "\(mode.title) \(blocked ? "blocked" : "unblocked")" }
    private var tint: Color { blocked ? .orange : .green }
    private var sideInset: CGFloat { screenWidth * 0.05 }
    // ANSI MacBook Air key faces, excluding the gap around each key.
    private var keyWidth: CGFloat {
        switch mode {
        case .keyboard: return 40.18 * mm
        case .trackpad: return 16.47 * mm
        case .both:     return 21.21 * mm
        case .none:     return 0
        }
    }
    private var announcement: String {
        blocked ? "\(title). \(mode.releaseInstruction) to unblock." : title
    }

    var body: some View {
        ZStack {
            if blocked, let key = mode.releaseKey {
                HStack {
                    keycap(key, left: true)
                    Spacer()
                    keycap(key, left: false)
                }
                .padding(.horizontal, sideInset)
                .transition(.opacity)
            }
            message
                .padding(.horizontal, sideInset + keyWidth + 12)
        }
        .frame(width: screenWidth)
        .frame(minHeight: max(94, 16.02 * mm))
        .padding(.vertical, 14)
        .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.12), value: blocked)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(announcement)
        .opacity(appeared || reduceMotion ? 1 : 0)
        .onChange(of: announcement, initial: true) {
            AccessibilityNotification.Announcement(announcement).post()
        }
        .task(id: blocked) {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.14)) { appeared = true }
            guard !blocked else { return }
            // Starting another block cancels the confirmation and its exit animation.
            do {
                try await Task.sleep(until: dismissAt - .milliseconds(200), tolerance: .zero)
                withAnimation(.easeIn(duration: 0.2)) { appeared = false }
                try await Task.sleep(until: dismissAt, tolerance: .zero)
                dismiss()
            } catch { return }
        }
    }

    @ViewBuilder
    private var message: some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            GlassEffectContainer {
                messageContent
                    .clipShape(Capsule())
                    .glassEffect(.regular, in: Capsule())
                    .glassEffectID("status", in: glass)
            }
        } else {
            messageContent
                .background {
                    if reduceTransparency {
                        Color(nsColor: .windowBackgroundColor)
                    } else {
                        VisualEffectView(material: .popover)
                    }
                }
                .boxedPane(radius: 35)
        }
    }

    private var messageContent: some View {
        HStack(spacing: AppTheme.Spacing.medium) {
            Image(systemName: blocked ? "lock.fill" : "lock.open.fill")
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(tint.opacity(0.9), in: Circle())
                .scaleEffect(appeared || reduceMotion ? 1 : 0.6)

            if appeared || reduceMotion {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.tiny) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .contentTransition(.opacity)
                    if blocked {
                        Text("\(mode.releaseInstruction) to unblock")
                            .font(.body)
                            .transition(.opacity)
                    }
                }
                .padding(.trailing, 8)
                .transition(.opacity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
    }

    private func keycap(_ key: String, left: Bool) -> some View {
        let face = RoundedRectangle(cornerRadius: 1.55 * mm, style: .continuous)
        // Shift is printed on the outer edge. Option and Command face the space bar.
        let leading = mode == .keyboard ? left : !left
        return VStack(alignment: leading ? .leading : .trailing, spacing: 0) {
            if mode != .keyboard {
                Image(systemName: key.lowercased())
                    .resizable()
                    .frame(width: (mode == .both ? 3.42 : 3.70) * mm, height: 3.4 * mm)
            }
            Spacer(minLength: 0)
            Text(key.lowercased())
                .font(.system(size: 3.3 * mm, weight: .light))
                .tracking((mode == .keyboard ? 0.24 : 0.13) * mm)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .foregroundStyle(Color(red: 0.95, green: 0.95, blue: 0.97))
        .padding(.horizontal, 2.7 * mm)
        .padding(.top, 2.9 * mm)
        .padding(.bottom, 2.1 * mm)
        .frame(width: keyWidth, height: 16.02 * mm, alignment: leading ? .leading : .trailing)
        .background(LinearGradient(colors: [Color(red: 0.161, green: 0.165, blue: 0.18),
                                            Color(red: 0.169, green: 0.173, blue: 0.19)],
                                   startPoint: .top, endPoint: .bottom), in: face)
        .overlay(face.strokeBorder(.white.opacity(0.2), lineWidth: 0.16 * mm))
        .background(face.inset(by: -0.44 * mm).fill(.black))
        .shadow(color: .black.opacity(0.3), radius: 0.5 * mm, y: 0.25 * mm)
        .offset(x: appeared || reduceMotion ? 0 : (left ? -28 : 28))
    }
}
