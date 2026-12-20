import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(ExerciseActivityController.self) private var exerciseActivity
    @Environment(\.trainingController) private var training
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Query private var exercises: [WorkoutExercise]
    @Query private var tags: [Tag]
    @AppStorage("appAccentColor") private var accentColorRawValue: String = ThemeColor.indigo.rawValue
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .metric
    @State private var motivationalPull = MotivationalPullState()
    @State var navigation = ExerciseNavigation()
    
    var body: some View {
        @Bindable var exerciseActivity = exerciseActivity
        @Bindable var navigation = navigation
        TabView(selection: $navigation.selectedTab) {
            Tab(value: AppTab.summary) {
                SummaryView(pull: $motivationalPull, isTabSelected: navigation.selectedTab == .summary)
            } label: {
                Image(systemName: "house.fill").accessibilityLabel("Summary")
            }
            Tab(value: AppTab.workouts) {
                WorkoutListView()
                    .modifier(TrainingMiniBarInset())
            } label: {
                Image(systemName: "list.bullet.clipboard").accessibilityLabel("Workouts")
            }
            Tab(value: AppTab.exercises) {
                ExerciseListView(navigation: navigation)
            } label: {
                Image(systemName: "dumbbell").accessibilityLabel("Exercises")
            }
            Tab(value: AppTab.settings) {
                SettingsView(exerciseActivity: exerciseActivity)
                    .modifier(TrainingMiniBarInset())
            } label: {
                Image(systemName: "gearshape").accessibilityLabel("Settings")
            }
        }
        .environment(navigation)
        .tabBarMinimizeBehavior(.never)
        .overlay {
            MotivationalPullOverlay(pull: motivationalPull)
        }
        .overlay {
            if navigation.selectedTab == .exercises, navigation.isGroupFilterExpanded,
               let frame = navigation.groupFilterFrame {
                GeometryReader { geometry in
                    let window = geometry.frame(in: .global)
                    let content = frame.offsetBy(dx: -window.minX, dy: -window.minY)
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    // Leave the cloud interactive inside the exercise screen and catch taps over the bars.
                    let outside = Path { path in
                        path.addRect(bounds)
                        path.addRect(content.intersection(bounds))
                    }
                    Color.clear
                        .contentShape(.interaction, outside, eoFill: true)
                        .onTapGesture { navigation.isGroupFilterExpanded = false }
                        .accessibilityHidden(true)
                }
                .ignoresSafeArea(.container)
            }
        }
        .onChange(of: tags.map { TagPaletteSnapshot(id: $0.persistentModelID, paletteID: $0.paletteColorID, hex: $0.colorHex) }, initial: true) {
            TagColorSynchronization.apply(ThemeColor.resolve(accentColorRawValue), to: tags)
        }
        .onChange(of: exercises.map { ExerciseSnapshot(content: $0.activityContent, isDone: $0.isDone) }, initial: true) {
            exerciseActivity.synchronize(exercises: exercises)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                training?.refresh()
                exerciseActivity.restore()
            }
        }
        .onChange(of: accentColorRawValue) {
            withAnimation(.easeInOut(duration: 0.3)) {
                TagColorSynchronization.apply(ThemeColor.resolve(accentColorRawValue), to: tags)
            }
            exerciseActivity.synchronize(exercises: exercises)
        }
        .onChange(of: weightUnit) {
            exerciseActivity.synchronize(exercises: exercises)
            training?.publishPhoneState()
        }
        .task { await exerciseActivity.observeLiveActivityAuthorization() }
        .onOpenURL { url in
            guard let route = TrainingActivityRoute(url: url), training != nil else { return }
            switch route {
            case .training:
                navigation.selectedTab = .summary
                navigation.showsTraining = true
            case .exercises:
                navigation.showsTraining = false
                navigation.showExerciseCatalog()
            }
        }
        .sheet(isPresented: $navigation.showsTraining) {
            if let training {
                NavigationStack {
                    Group {
                        if let run = training.run, run.isActive {
                            CurrentTrainingView(controller: training, run: run, exercises: exercises)
                        } else {
                            TrainingView(controller: training)
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") { navigation.showsTraining = false }
                                .labelStyle(.iconOnly)
                        }
                    }
                }
                .environment(navigation)
                .presentationDragIndicator(.visible)
                .onChange(of: training.hasActiveSession) { _, isActive in
                    if !isActive, training.run?.healthSaveError == nil { navigation.showsTraining = false }
                }
            }
        }
        .alert("Live Activity", isPresented: $exerciseActivity.showingLiveActivityPermissionAlert) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text("Live Activities are disabled for Workoutes.")
        }
        .alert(training?.errorMessage != nil ? "Training" : "Exercise Session", isPresented: Binding(
            get: { exerciseActivity.errorMessage != nil || training?.errorMessage != nil },
            set: { if !$0 { exerciseActivity.errorMessage = nil; training?.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { exerciseActivity.errorMessage = nil; training?.errorMessage = nil }
        } message: {
            Text(training?.errorMessage ?? exerciseActivity.errorMessage ?? "")
        }
    }
}

private struct TagPaletteSnapshot: Equatable {
    let id: PersistentIdentifier
    let paletteID: String?
    let hex: String
}

private struct ExerciseSnapshot: Equatable {
    let content: ExerciseActivityAttributes.ContentState
    let isDone: Bool
}

#Preview {
    ContentView()
        .environment(ExerciseActivityController())
        .modelContainer(for: Workout.self, inMemory: true)
}
