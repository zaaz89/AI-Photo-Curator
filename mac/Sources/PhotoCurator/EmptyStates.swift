import CuratorCore
import SwiftUI

// M15 package 3B: empty and loading states. Calm, still and clear: one symbol that greets once, one sentence, one
// big target. No loops: the skeleton is static and the real content arrives with one short fade.

/// No album yet (replaces `EmptyAlbums`): a large photo-stack symbol that greets once, one calm sentence, and a big
/// drop zone holding the one primary action. Dropping folders anywhere on the zone makes a new album with them (as
/// before); "Choose Folders…" opens the folder panel first and makes the album only if folders were chosen (⌘N, F2).
/// The one place, with the first folder panel, that says the originals are only read.
struct EmptyAlbumsState: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var targeted = false

    var body: some View {
        VStack(spacing: Space.xxxl) {
            VStack(spacing: Space.l) {
                Image(systemName: "photo.stack")
                    .font(TypeRole.heroSymbol)
                    .imageScale(.large)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    // Once when the page appears, and once more when folders are dragged over the zone.
                    .symbolBounce(on: targeted)
                    .padding(.bottom, Space.xs)
                    .accessibilityHidden(true)
                Text(library.tr("emptyTitle")).font(TypeRole.pageTitle)
                Text(library.tr("emptyLead")).font(.title3).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 520)
                    .fixedSize(horizontal: false, vertical: true)
            }
            dropZone
            Label(library.tr("readOnlyNote"), systemImage: "lock.shield")
                .font(TypeRole.supporting).foregroundStyle(.secondary)
        }
        .padding(Space.giant)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // A soft, static light behind the symbol: depth without motion or blur.
            RadialGradient(colors: [Color.accentColor.opacity(0.10), .clear], center: .init(x: 0.5, y: 0.3),
                           startRadius: 0, endRadius: 420)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }

    /// The drop zone: a dashed rounded border that lights up in the accent colour while folders hover over it, with
    /// the primary button inside, so the two ways in sit in one place.
    var dropZone: some View {
        VStack(spacing: Space.l) {
            Image(systemName: targeted ? "folder.fill.badge.plus" : "folder.badge.plus")
                .font(.title)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            Text(library.tr(targeted ? "emptyDropRelease" : "emptyDropHere"))
                .font(TypeRole.cardTitle)
                .foregroundStyle(targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .contentTransition(.opacity)
            Button { library.newAlbum() } label: {
                Label(library.tr("chooseFoldersButton"), systemImage: "folder")
                    .padding(.horizontal, Space.m)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            .help(library.tr("newAlbumButton") + "  (⌘N)")
        }
        .padding(Space.huge)
        .frame(maxWidth: 560, minHeight: 220)
        .background {
            RoundedRectangle(cornerRadius: Radius.card)
                .fill(targeted ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.025))
            RoundedRectangle(cornerRadius: Radius.card)
                .strokeBorder(style: StrokeStyle(lineWidth: targeted ? 2.5 : 1.5, dash: [8, 6]))
                .foregroundStyle(targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
        }
        .shadow(color: Color.accentColor.opacity(targeted ? 0.25 : 0), radius: Space.xl)
        // Under Reduce Motion only the colours change.
        .scaleEffect(targeted && !reduceMotion ? 1.015 : 1)
        .contentShape(.rect(cornerRadius: Radius.card))
        .dropDestination(for: URL.self) { urls, _ in
            library.newAlbum(with: urls)
            return true
        } isTargeted: { targeted = $0 }
        .motionAnimation(.quick, value: targeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(library.tr("emptyDropHere"))
    }
}

/// A still skeleton of photo tiles while a grid loads: rounded placeholders in the grid's own size and spacing, no
/// shimmer and no loop. Hidden from VoiceOver except for one "Loading photos" label.
struct LoadingTiles: View {
    var side: CGFloat = 160
    var spacing: CGFloat = Space.xs
    var count = 24
    var lang: Lang = .en

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: side, maximum: side * 1.6), spacing: spacing)], spacing: spacing) {
            ForEach(0..<count, id: \.self) { i in
                RoundedRectangle(cornerRadius: Radius.small)
                    .fill(.fill.quaternary)
                    .frame(height: side)
                    // A quiet falloff down the page instead of a shimmer: later rows are a little fainter.
                    .opacity(1 - Double(i) / Double(max(count, 1)) * 0.5)
            }
        }
        .padding(.horizontal, Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Strings.text("loadingPhotos", lang))
    }
}

/// Shows `LoadingTiles` until `loading` turns false, then the real content with one short fade (`fade`, 0.2 s;
/// Reduce Motion keeps the fade, it does not move). Nothing repeats.
struct LoadingSwap<Content: View>: View {
    let loading: Bool
    var side: CGFloat = 160
    var lang: Lang = .en
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            if loading {
                LoadingTiles(side: side, lang: lang).transition(.opacity)
            } else {
                content().transition(.opacity)
            }
        }
        .motionAnimation(.fade, value: loading)
    }
}
