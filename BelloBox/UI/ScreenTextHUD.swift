import AppKit
import SwiftUI

/// The small confirmation for "Copy Text from Screen". It never takes the keyboard,
/// so the user can paste straight into the app they were in.
@MainActor
final class ScreenTextHUDModel: ObservableObject {
    enum State: Equatable {
        case reading
        case copied(ScreenText)
        case failed(String)
        case needsPermission
    }

    @Published private(set) var state: State = .reading
    var onClose: () -> Void = {}
    var onEdit: (String) -> Void = { _ in }
    var onOpenLink: (URL) -> Void = { _ in }
    var onRetry: () -> Void = {}
    var onOpenPermission: () -> Void = {}

    private var task: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?
    private var isHovering = false
    private let visibleSeconds: Double

    init(visibleSeconds: Double = 5) { self.visibleSeconds = visibleSeconds }

    func start(_ document: ScreenshotDocument, reader: ScreenTextReader, options: OCROptions, pasteboard: NSPasteboard) {
        task?.cancel()
        state = .reading
        task = Task { [weak self] in
            do {
                let found = try await reader.read(document, options: options)
                guard let self, !Task.isCancelled else { return }
                pasteboard.clearContents()
                self.finish(pasteboard.setString(found.text, forType: .string) ? .copied(found) : .failed("The text could not be copied."))
            } catch is CancellationError {
            } catch OCRError.noTextFound {
                self?.finish(.failed("No text found there. Nothing was copied."))
            } catch {
                self?.finish(.failed(error.localizedDescription))
            }
        }
    }

    func showPermissionNeeded() { state = .needsPermission }

    func hover(_ inside: Bool) {
        isHovering = inside
        inside ? dismissal?.cancel() : scheduleDismissal()
    }

    func cancel() {
        task?.cancel()
        dismissal?.cancel()
    }

    private func finish(_ result: State) {
        guard !Task.isCancelled else { return }
        state = result
        if !isHovering { scheduleDismissal() }
    }

    private func scheduleDismissal() {
        dismissal?.cancel()
        // Reading has no result yet, and a missing permission waits for the user.
        guard state != .reading, state != .needsPermission else { return }
        dismissal = Task { [weak self, visibleSeconds] in
            try? await Task.sleep(nanoseconds: UInt64(visibleSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.onClose()
        }
    }
}

struct ScreenTextHUDView: View {
    static let width: CGFloat = 340
    @ObservedObject var model: ScreenTextHUDModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                icon.frame(width: 18, height: 18)
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(BoxTheme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: model.onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(ToolIconButtonStyle()).accessibilityLabel("Close")
            }
            if case .copied(let found) = model.state {
                Text(found.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(size: 12)).foregroundStyle(BoxTheme.secondaryText)
                    .lineLimit(3).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("screenTextPreview")
            }
            if hasActions { HStack(spacing: 8) { Spacer(minLength: 0); actions } }
        }
        .padding(12)
        .frame(width: Self.width, alignment: .leading)
        .onHover(perform: model.hover)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screenTextHUD")
    }

    @ViewBuilder private var icon: some View {
        switch model.state {
        case .reading: ProgressView().controlSize(.small)
        case .copied: Image(systemName: "checkmark.circle.fill").foregroundStyle(BoxTheme.success)
        case .failed: Image(systemName: "text.viewfinder").foregroundStyle(BoxTheme.secondaryText)
        case .needsPermission: Image(systemName: "lock").foregroundStyle(BoxTheme.warning)
        }
    }

    private var title: String {
        switch model.state {
        case .reading: return "Reading text…"
        case .copied(let found): return found.summary
        case .failed(let message): return message
        case .needsPermission: return "Allow Screen Recording so Bello Box can read text on your screen."
        }
    }

    private var hasActions: Bool { model.state != .reading }

    @ViewBuilder private var actions: some View {
        switch model.state {
        case .reading: EmptyView()
        case .copied(let found):
            if let link = found.link { Button("Open Link") { model.onOpenLink(link) }.buttonStyle(SecondaryButtonStyle()) }
            Button("Edit Text") { model.onEdit(found.text) }.buttonStyle(SecondaryButtonStyle())
        case .failed: Button("Try Again", action: model.onRetry).buttonStyle(SecondaryButtonStyle())
        case .needsPermission: Button("Open System Settings", action: model.onOpenPermission).buttonStyle(SecondaryButtonStyle())
        }
    }
}

final class ScreenTextHUDPanel: NSPanel {
    init(model: ScreenTextHUDModel, settings: AppSettings) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        title = "Copy Text from Screen"
        contentView = NSHostingView(rootView: ScreenTextHUDView(model: model)
            .workspaceBackground(role: .popup).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .windowSurfacePreferences(settings))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Below the area that was read, above it when there is no room.
    static func origin(for size: CGSize, beside area: CGRect, visibleFrame: CGRect) -> CGPoint {
        let below = area.minY - size.height - 12
        let y = below >= visibleFrame.minY + 6 ? below : area.maxY + 12
        return ScreenPlacement.clamp(origin: CGPoint(x: area.midX - size.width / 2, y: y), size: size, visibleFrame: visibleFrame)
    }

    /// The card grows and shrinks with its message; its top edge stays put.
    func place(beside area: CGRect) {
        let size = contentView?.fittingSize ?? .zero
        let screen = ScreenPlacement.screen(containing: CGPoint(x: area.midX, y: area.midY))
        setFrame(CGRect(origin: Self.origin(for: size, beside: area, visibleFrame: screen.visibleFrame), size: size), display: true)
    }
}
