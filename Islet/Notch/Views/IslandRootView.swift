import SwiftUI

struct IslandRootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var state = model.state
        let presentation = state.presentation
        let layout = state.layout(for: presentation)

        VStack(spacing: 0) {
            IslandContainer(presentation: presentation, layout: layout)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: ShelfService.acceptedTypes, isTargeted: $state.isDropTargeted) { providers in
            guard model.settings.shelfEnabled else { return false }
            model.shelf.add(providers: providers)
            state.expand(tab: .shelf)
            return true
        }
    }
}

private struct IslandContainer: View {
    @Environment(AppModel.self) private var model
    @Namespace private var namespace
    let presentation: IslandPresentation
    let layout: IslandLayout

    var body: some View {
        let shape = NotchShape(topCornerRadius: layout.topRadius, bottomCornerRadius: layout.bottomRadius)
        let shadowOpacity = layout.showsShadow && model.settings.enableShadow ? 0.5 : 0

        ZStack(alignment: .top) {
            IslandContent(presentation: presentation, layout: layout)
                .id(presentation.key)
                .transition(.island)
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .clipShape(shape)
        // The shadow is cast by the plain shape only, so it stays cheap while content blurs.
        .background {
            shape
                .fill(.black)
                .shadow(color: .black.opacity(shadowOpacity), radius: 18, y: 8)
        }
        .contentShape(shape)
        .opacity(layout.isHidden ? 0 : 1)
        .environment(\.islandNamespace, namespace)
        .animation(presentation == .closed ? .islandClose : .islandOpen, value: layout)
        .preferredColorScheme(.dark)
    }
}

private struct IslandContent: View {
    @Environment(AppModel.self) private var model
    let presentation: IslandPresentation
    let layout: IslandLayout

    var body: some View {
        switch presentation {
        case .closed:
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { model.state.expand() }
        case .compact(.music):
            CompactMusicView(layout: layout)
        case .compact(.timer):
            CompactTimerView(layout: layout)
        case .compact(.download):
            CompactDownloadView(layout: layout)
        case .compact(.call):
            CompactCallView(layout: layout)
        case .compact(.recording):
            CompactRecordingView(layout: layout)
        case .compact(.dictation):
            CompactDictationView(layout: layout)
        case .faceSetup:
            FaceSetupView(layout: layout)
        case .peek:
            MiniPlayerView(layout: layout)
        case .transient(let activity):
            TransientActivityView(activity: activity, layout: layout)
        case .expanded:
            ExpandedIslandView(layout: layout)
        }
    }
}
