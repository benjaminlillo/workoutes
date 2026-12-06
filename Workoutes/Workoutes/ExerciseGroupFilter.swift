import SwiftData
import SwiftUI

struct ExerciseGroupFilter: View {
    let groups: [TagGroup]
    @Binding var selection: PersistentIdentifier?
    @Binding var isExpanded: Bool
    var bottomClearance: CGFloat = 0

    @AppStorage("appAccentColor") private var accentColorRawValue = ThemeColor.indigo.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var idealNameWidth: CGFloat = 0
    @State private var cloudPhase = CloudPhase.hidden
    @State private var isCloudDragging = false
    @State private var lastCloudRelease: ContinuousClock.Instant?

    private enum CloudPhase {
        case hidden, opening, open, closing

        var revealsPills: Bool { self == .opening || self == .open }
    }

    static let buttonSize: CGFloat = 52
    static let bottomPadding: CGFloat = 12
    private let sidePadding: CGFloat = 20
    private let labelPadding: CGFloat = 12
    private let iconSize: CGFloat = 34
    private let iconNameSpacing: CGFloat = 8

    private var selectedGroup: TagGroup? {
        groups.first { $0.persistentModelID == selection }
    }

    private var theme: ThemeColor { ThemeColor.resolve(accentColorRawValue) }
    private var glassMotion: Animation? { reduceMotion ? nil : .smooth(duration: 0.42) }

    var body: some View {
        ZStack {
            backdrop
            GeometryReader { geometry in
                ZStack(alignment: .bottomTrailing) {
                    if isExpanded || cloudPhase != .hidden {
                        cloud(in: geometry)
                            .allowsHitTesting(isExpanded && cloudPhase == .open)
                            .accessibilityHidden(!isExpanded || cloudPhase != .open)
                    }

                    trigger(availableWidth: geometry.size.width - sidePadding * 2)
                        .padding(.trailing, sidePadding)
                        .padding(.bottom, Self.bottomPadding)
                        .animation(glassMotion, value: isExpanded)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
            .padding(.bottom, bottomClearance)
        }
        .sensoryFeedback(.selection, trigger: selection)
        .task(id: isExpanded) { await updateCloudPresentation() }
        .onDisappear {
            isExpanded = false
            cloudPhase = .hidden
        }
    }

    private var backdrop: some View {
        ZStack {
            if isExpanded {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color.black.opacity(colorScheme == .dark ? 0.14 : 0.08))
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: reduceMotion ? 0.16 : (isExpanded ? 0.19 : 0.25)), value: isExpanded)
        .contentShape(.rect)
        .onTapGesture(perform: dismissFromBackground)
        .allowsHitTesting(isExpanded)
        .accessibilityHidden(true)
    }

    private var acceptsCloudTap: Bool {
        guard !isCloudDragging else { return false }
        // The window recognizer can end before the underlying SwiftUI tap is delivered.
        return lastCloudRelease.map { $0.duration(to: .now) >= .milliseconds(60) } ?? true
    }

    private var cloudDragging: Binding<Bool> {
        Binding(get: { isCloudDragging }, set: { dragging in
            isCloudDragging = dragging
            if !dragging { lastCloudRelease = .now }
        })
    }

    private func dismissFromBackground() {
        if acceptsCloudTap { isExpanded = false }
    }

    private func trigger(availableWidth: CGFloat) -> some View {
        let group = selectedGroup
        let name = group?.name ?? ""
        let nameLeading = labelPadding + iconSize + iconNameSpacing
        let namedWidth = min(idealNameWidth + nameLeading + labelPadding, min(180, availableWidth * 0.45))
        let showsName = group != nil && !isExpanded
        let width = showsName ? max(Self.buttonSize, namedWidth) : Self.buttonSize

        return Button {
            isExpanded.toggle()
        } label: {
            ZStack {
                Color.clear
                if let group {
                    ExerciseGroupIcon(group: group)
                        .id(group.persistentModelID)
                        .transition(.identity)
                        .opacity(isExpanded ? 0 : 1)
                }
            }
            .transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            }
            .frame(width: iconSize, height: iconSize)
            .padding(.leading, showsName ? labelPadding : (Self.buttonSize - iconSize) / 2)
            .frame(width: width, height: Self.buttonSize, alignment: .leading)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .overlay(alignment: .trailing) {
            ZStack {
                Image(systemName: "line.3.horizontal.decrease")
                    .opacity(group == nil && !isExpanded ? 1 : 0)
                Image(systemName: "xmark")
                    .opacity(isExpanded ? 1 : 0)
            }
            .font(.system(size: ExerciseToolbarStyle.symbolSize, weight: .medium))
            .transaction { $0.animation = nil }
            .frame(width: Self.buttonSize, height: Self.buttonSize)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay(alignment: .trailing) {
            // Keep the name on the closed capsule's baseline as it fades.
            groupName(name)
                .frame(width: max(0, namedWidth - nameLeading - labelPadding), alignment: .leading)
                .padding(.leading, nameLeading)
                .frame(width: namedWidth, height: Self.buttonSize, alignment: .leading)
                .opacity(showsName ? 1 : 0)
                .animation(reduceMotion ? nil : (showsName ? .easeOut(duration: 0.17).delay(0.26) : .easeOut(duration: 0.08)),
                           value: showsName)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background {
            groupName(name)
                .fixedSize(horizontal: true, vertical: false)
                .hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.up) } action: { idealNameWidth = $0 }
        }
        .animation(glassMotion, value: selection)
        .animation(glassMotion, value: namedWidth)
        .accessibilityLabel(isExpanded ? Text("Close") : Text("Filter by Group"))
        .accessibilityValue(group?.name ?? String(localized: "All Exercises"))
        .accessibilityIdentifier(isExpanded ? "close-group-filter" : "exercise-group-filter")
    }

    private func groupName(_ name: String) -> some View {
        Text(verbatim: name)
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
    }

    private func cloud(in geometry: GeometryProxy) -> some View {
        let viewport = geometry.size
        let width = max(1, min(viewport.width - sidePadding * 2, 520))
        let bottomGap = Self.bottomPadding + Self.buttonSize + 12
        let height = max(1, min(viewport.height - bottomGap - 12, 520))
        let frame = geometry.frame(in: .global)
        let origin = CGPoint(x: frame.maxX - sidePadding - Self.buttonSize / 2,
                             y: frame.maxY - Self.bottomPadding - Self.buttonSize / 2)

        return ExerciseGroupCloudSelector(groups: groups, selection: selection, theme: theme,
                                         origin: origin, revealed: cloudPhase.revealsPills,
                                         isInteractive: isExpanded && cloudPhase == .open && scenePhase == .active,
                                         isDragging: cloudDragging, dismiss: dismissFromBackground) { id in
            guard acceptsCloudTap else { return }
            selection = selection == id ? nil : id
            isExpanded = false
        }
        .frame(width: width, height: height)
        .transition(.identity)
        .padding(.trailing, sidePadding)
        .padding(.bottom, bottomGap)
        .accessibilityAction(.escape) { isExpanded = false }
    }

    private func updateCloudPresentation() async {
        do {
            if isExpanded {
                if cloudPhase == .hidden {
                    // Lay out the destinations before starting the staggered flights.
                    try await Task.sleep(for: .milliseconds(20))
                }
                cloudPhase = .opening
                try await Task.sleep(for: .milliseconds(reduceMotion ? 160 : 430))
                cloudPhase = .open
            } else if cloudPhase != .hidden {
                cloudPhase = .closing
                try await Task.sleep(for: .milliseconds(reduceMotion ? 160 : 360))
                cloudPhase = .hidden
            }
        } catch {
            // A new tap cancels the previous phase and reverses the animation from its current position.
        }
    }
}

struct ExerciseGroupCloudSelector: View {
    let groups: [TagGroup]
    let selection: PersistentIdentifier?
    let theme: ThemeColor
    let origin: CGPoint
    let revealed: Bool
    let isInteractive: Bool
    let isDragging: Binding<Bool>
    let dismiss: () -> Void
    let select: (PersistentIdentifier) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let viewport = geometry.frame(in: .global)
            ScrollView {
                WorkoutGroupCloud(groups: groups, theme: theme, isInteractive: isInteractive,
                                  revealed: revealed, isDragging: isDragging,
                                  filterOrigin: origin, filterViewport: viewport,
                                  onBackgroundTap: dismiss) { group in
                    option(group)
                }
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            // Let the capsules travel past the viewport to reach the filter button.
            .scrollClipDisabled(!isInteractive)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter by Group")
        .accessibilityIdentifier("exercise-group-cloud")
    }

    private func option(_ group: TagGroup) -> some View {
        let id = group.persistentModelID
        let isSelected = id == selection
        let tint = isSelected ? Color(hex: group.resolvedColorHex(for: theme)) : nil
        return WorkoutGroupCapsule(glow: tint, action: { select(id) }) {
            HStack(spacing: 8) {
                ExerciseGroupIcon(group: group)
                Text(verbatim: group.name)
            }
            // The capsule backgrounds can overlap at the button, so fade their contents separately.
            .opacity(revealed ? 1 : 0)
            .animation(reduceMotion ? nil : (revealed ? .easeOut(duration: 0.12).delay(0.14) : .easeOut(duration: 0.07)),
                       value: revealed)
        }
        .accessibilityLabel(Text(verbatim: group.name))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct ExerciseGroupIcon: View {
    let group: TagGroup
    var color: Color = .primary

    var body: some View {
        let icons = group.compositionIcons
        Group {
            if icons.isEmpty {
                Image(systemName: "tag")
                    .font(.system(size: ExerciseToolbarStyle.symbolSize, weight: .medium))
                    .foregroundStyle(color)
            } else {
                TintedMuscleComposition(icons: icons, color: color)
            }
        }
        .frame(width: 34, height: 34)
        .accessibilityHidden(true)
    }
}
