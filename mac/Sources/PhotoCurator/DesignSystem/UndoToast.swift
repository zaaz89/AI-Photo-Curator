import AppKit
import SwiftUI
import CuratorCore

// The undo toast (M12c): one reusable confirmation for reversible actions ("Put back 3 photos · Undo").
// It floats over the page (a floating control, so glass is allowed), is announced to VoiceOver, and leaves
// after a few seconds, but never while the pointer is on it or while VoiceOver runs (A11, WCAG 2.2.1: the owner
// must be able to reach Undo). Undo goes through the window's undo manager (`LibraryModel.undoLast`), the same one
// Cmd+Z uses, so both always agree.

struct UndoToastInfo: Equatable, Identifiable {
    let id = UUID()
    let text: String
}

struct UndoToast: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Seconds the toast stays (not counting time under the pointer); long enough to read and reach the button.
    static let seconds = 10

    var body: some View {
        ZStack {
            if let t = library.undoToast {
                HStack(spacing: Space.l) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(StatusColor.kept)
                        .symbolBounce(on: t.id)                 // M12f: keep / left out / put back lands
                        .accessibilityHidden(true)
                    Text(t.text).font(TypeRole.supporting).lineLimit(2)
                    Button(library.tr("undo")) { library.undoLast() }
                        .buttonStyle(.borderless)
                        .fontWeight(.semibold)
                    Button { dismiss(t) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(library.tr("dismiss"))
                }
                .padding(.horizontal, Space.xl).padding(.vertical, Space.m)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, Space.xl)
                .motionTransition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .task(id: t.id) { AccessibilityNotification.Announcement(t.text).post() }
                .pausingAutoDismiss(id: t.id, after: Double(Self.seconds)) { dismiss(t) }
            }
        }
        .animation(Motion.animation(.arrive, reduceMotion: reduceMotion), value: library.undoToast)
    }

    private func dismiss(_ t: UndoToastInfo) {
        guard library.undoToast?.id == t.id else { return }
        library.undoToast = nil
    }
}

// MARK: auto-dismiss that waits for the owner (A11)

/// Counts down only while the pointer is not on the view and VoiceOver is off; then runs `perform` once per `id`.
/// With VoiceOver running the view stays until it is dismissed or replaced, so Undo can always be reached.
/// For transient floating messages (the undo toast, the message banner); errors never auto-dismiss.
struct PausingAutoDismiss<ID: Equatable>: ViewModifier {
    let id: ID
    let seconds: Double
    let perform: @MainActor () -> Void
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .task(id: id) {
                let step = 0.25
                var remaining = seconds
                while remaining > 0 {
                    try? await Task.sleep(for: .milliseconds(250))
                    if Task.isCancelled { return }
                    if hovering || NSWorkspace.shared.isVoiceOverEnabled { continue }
                    remaining -= step
                }
                perform()
            }
    }
}

extension View {
    /// `.pausingAutoDismiss(id: message, after: 6) { library.message = nil }`: see `PausingAutoDismiss`.
    func pausingAutoDismiss<ID: Equatable>(id: ID, after seconds: Double, perform: @escaping @MainActor () -> Void) -> some View {
        modifier(PausingAutoDismiss(id: id, seconds: seconds, perform: perform))
    }
}
