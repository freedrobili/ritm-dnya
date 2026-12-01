import SwiftData
import SwiftUI

@main struct PlanerApp: App {
    private let container: ModelContainer
    init() {
        let schema = Schema([PlannerTask.self, TaskProject.self, ChecklistItem.self, PlannerTag.self, ClassMeeting.self, PlannerPerson.self, Habit.self, HabitMark.self, PlannerSetting.self])
        let configuration = ModelConfiguration("Planer", schema: schema, isStoredInMemoryOnly: false)
        do {
            container = try ModelContainer(for: schema, configurations: [configuration])
            let context = ModelContext(container)
            let settings = try context.fetch(FetchDescriptor<PlannerSetting>())
            try addStarterWorkouts(in: context, settings: settings)
            try assignTaskSections(in: context, settings: settings)
            AppearanceMigration.restore(from: Dictionary(uniqueKeysWithValues: settings.map { ($0.key, $0.value) }))
        } catch { fatalError("Не удалось открыть локальную базу планера: \(error)") }
    }
    var body: some Scene {
        WindowGroup("Ритм дня") { ContentView().modelContainer(container).frame(minWidth: 1100, minHeight: 680) }
            .windowResizability(.contentMinSize)
            .commands { SidebarCommands() }
    }
}

@MainActor
func assignTaskSections(in context: ModelContext, settings: [PlannerSetting]) throws {
    let request = FetchDescriptor<PlannerTask>(predicate: #Predicate { $0.isBoardTask == nil })
    let unassignedTasks = try context.fetch(request)
    guard !unassignedTasks.isEmpty else { return }

    let importedIDs = SharedScheduleStore.importedTaskIDs(from: settings)
    for task in unassignedTasks {
        task.isBoardTask = task.legacyID == nil && !importedIDs.contains(task.id)
            && task.startsAt == nil && task.endsAt == nil
            && task.tagIDs.isEmpty && task.details.isEmpty && task.icon == nil
            && task.day == task.createdAt.plannerDay
    }
    try context.save()
}

@MainActor
func addStarterWorkouts(in context: ModelContext, settings: [PlannerSetting]) throws {
    let key = "workouts.starterTypesAdded"
    guard !settings.contains(where: { $0.key == key }) else { return }

    let existing = try context.fetch(FetchDescriptor<Habit>())
    let names = Set(existing.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
    var position = (existing.map(\.position).max() ?? -1) + 1
    for (name, color) in [("Зал", "purple"), ("Бег", "green"), ("Бокс", "orange"), ("Плавание", "blue")] {
        guard !names.contains(name.lowercased()) else { continue }
        context.insert(Habit(name: name, color: color, position: position))
        position += 1
    }
    context.insert(PlannerSetting(key: key, value: "1"))
    try context.save()
}
