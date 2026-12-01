import SwiftData
import SwiftUI

struct TasksView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.rhythmPalette) private var palette
    @Query(sort: \PlannerTask.createdAt, order: .reverse) private var tasks: [PlannerTask]
    @Query(filter: #Predicate<TaskProject> { $0.personID == nil }, sort: \TaskProject.name) private var projects: [TaskProject]
    @Query private var allItems: [ChecklistItem]
    @Query private var settings: [PlannerSetting]
    @AppStorage("planner.selectedProjectID") private var previousProjectID = ""
    @State private var showingProjectEditor = false
    @State private var editingProject: TaskProject?
    @State private var projectName = ""
    @State private var expandedTasks: Set<UUID> = []
    @State private var targetedColumn: Stage?
    @State private var hoveredColumn: Stage?
    @State private var composingIn: Stage?
    @State private var deletedTasks: [PlannerTask] = []
    @State private var newTitle = ""
    @State private var editingTask: PlannerTask?
    @State private var subtaskFocus: (taskID: UUID, request: UUID)?
    @FocusState private var focusedField: Field?
    @State private var dropTarget: UUID?
    @State private var saveError = false

    private enum Stage: String, CaseIterable {
        case backlog = "Бэклог"
        case inProgress = "В работе"
        case done = "Выполнено"

        init(_ task: PlannerTask) {
            if task.isDone { self = .done }
            else if task.isInProgress { self = .inProgress }
            else { self = .backlog }
        }
    }

    private enum Field: Hashable {
        case newTask(Stage)
        case addTask(Stage)
    }

    private static let selectedProjectKey = "tasks.selectedProject"

    private var selectedProject: TaskProject? {
        let savedID = settings.first { $0.key == Self.selectedProjectKey }?.value ?? previousProjectID
        guard let id = UUID(uuidString: savedID) else { return nil }
        return projects.first { $0.id == id }
    }

    private var projectID: UUID? { selectedProject?.id }

    private var trimmedProjectName: String { projectName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicateProjectName: Bool {
        projects.contains {
            $0.id != editingProject?.id && $0.name.localizedCaseInsensitiveCompare(trimmedProjectName) == .orderedSame
        }
    }

    private func orderKey(for projectID: UUID?) -> String {
        let ownerKey = "tasks.order.me"
        return projectID.map { ownerKey + ".project." + $0.uuidString } ?? ownerKey
    }

    private enum Target: Hashable {
        case column(Stage)
        case card(UUID)
    }

    private struct BoardFrames: PreferenceKey {
        static let defaultValue: [Target: CGRect] = [:]
        static func reduce(value: inout [Target: CGRect], nextValue: () -> [Target: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }

    @State private var frames: [Target: CGRect] = [:]
    @GestureState private var drag: DragGesture.Value?
    @State private var draggedTask: PlannerTask?
    private let boardSpace = "taskBoard"

    private func bounds(_ target: Target) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: BoardFrames.self, value: [target: geometry.frame(in: .named(boardSpace))])
        }
    }

    var body: some View {
        let ordered = orderedTasks(in: projectID)
        let itemsByTask = Dictionary(grouping: allItems, by: \.taskID)

        VStack(alignment: .leading, spacing: 18) {
            header
            HStack(alignment: .top, spacing: 12) {
                ForEach(Stage.allCases, id: \.self) { stage in
                    column(stage, cards: ordered.filter { Stage($0) == stage }, itemsByTask: itemsByTask)
                }
            }
            .id(projectID)
            if let task = deletedTasks.last(where: { $0.personID == nil && $0.projectID == projectID }) {
                undoDeletion(task)
            }
        }
        .padding([.top, .horizontal], 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topLeading) {
            if let drag, let draggedTask {
                Text(draggedTask.title)
                    .lineLimit(1)
                    .frame(width: 170, alignment: .leading)
                    .rhythmCard(padding: 8)
                    .shadow(radius: 4)
                    .position(drag.location)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(name: boardSpace)
        .onPreferenceChange(BoardFrames.self) { [binding = $frames] values in binding.wrappedValue = values }
        .onChange(of: drag == nil) { _, ended in
            if ended { targetedColumn = nil; dropTarget = nil; draggedTask = nil }
        }
        .onChange(of: projectID) { _, _ in
            leaveComposer()
        }
        .sheet(isPresented: $showingProjectEditor) { projectEditor }
        .sheet(item: $editingTask) { task in
            BoardTaskEditor(task: task)
        }
        .alert("Не удалось сохранить изменения", isPresented: $saveError) {
            Button("Хорошо") {}
        }
    }

    private func column(_ stage: Stage, cards: [PlannerTask], itemsByTask: [UUID: [ChecklistItem]]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(stage.rawValue).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(String(cards.count)).monospacedDigit().foregroundStyle(palette.muted)
            }
            Divider()
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, task in
                        taskCard(task, items: itemsByTask[task.id, default: []], cards: cards, index: index, stage: stage)
                            .contentShape(Rectangle())
                            .background(bounds(.card(task.id)))
                            .simultaneousGesture(cardDrag(task))
                    }
                    if composingIn == stage {
                        composer(in: stage)
                    } else {
                        addTaskRow(in: stage)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.sidebar, in: RoundedRectangle(cornerRadius: palette.radius))
        .overlay {
            RoundedRectangle(cornerRadius: palette.radius)
                .strokeBorder(targetedColumn == stage ? palette.accent : palette.line)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .background(bounds(.column(stage)))
        .onHover { inside in
            if inside { hoveredColumn = stage }
            else if hoveredColumn == stage { hoveredColumn = nil }
        }
    }

    private func destination(at point: CGPoint) -> (Stage, UUID?)? {
        guard let stage = Stage.allCases.first(where: { frames[.column($0)]?.contains(point) == true }) else { return nil }
        let card = tasks.first {
            $0.isBoardTask == true && $0.personID == nil && $0.projectID == projectID
                && $0.deletedAt == nil && Stage($0) == stage && frames[.card($0.id)]?.contains(point) == true
        }
        return (stage, card?.id)
    }

    private func cardDrag(_ task: PlannerTask) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(boardSpace))
            .updating($drag) { value, state, _ in state = value }
            .onChanged { value in
                draggedTask = task
                let target = destination(at: value.location)
                targetedColumn = target?.0
                dropTarget = target?.1
            }
            .onEnded { value in
                if let (stage, card) = destination(at: value.location) {
                    _ = move(task.id, to: stage, onto: card)
                }
            }
    }

    private var header: some View {
        let title = selectedProject?.name ?? "Без проекта"
        return HStack(spacing: 6) {
            Menu {
                projectOption("Без проекта", id: nil)
                ForEach(projects) { project in
                    projectOption(project.name, id: project.id)
                }
                Divider()
                Button("Новый проект", systemImage: "plus") { openProjectEditor() }
            } label: {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .lineLimit(2)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.muted)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel(title)
            .help("Выбрать проект")

            if let selectedProject {
                Button {
                    openProjectEditor(selectedProject)
                } label: {
                    Image(systemName: "pencil")
                        .font(.subheadline)
                        .foregroundStyle(palette.muted)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(RhythmPressStyle())
                .accessibilityLabel("Переименовать проект")
                .help("Переименовать проект")
            }
        }
    }

    private func projectOption(_ name: String, id: UUID?) -> some View {
        Button {
            setSetting(Self.selectedProjectKey, to: id?.uuidString ?? "")
            save()
        } label: {
            if id == projectID {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
        .accessibilityAddTraits(id == projectID ? .isSelected : [])
    }

    private func openProjectEditor(_ project: TaskProject? = nil) {
        editingProject = project
        projectName = project?.name ?? ""
        showingProjectEditor = true
    }

    private var projectEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(editingProject == nil ? "Новый проект" : "Переименовать проект").font(.title2.bold())
            TextField("Название проекта", text: $projectName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(saveProject)
            if duplicateProjectName {
                Text("Проект с таким названием уже есть")
                    .font(.caption)
                    .foregroundStyle(palette.muted)
            }
            HStack {
                Spacer()
                Button("Отмена") { showingProjectEditor = false }
                    .keyboardShortcut(.cancelAction)
                Button(editingProject == nil ? "Создать" : "Сохранить", action: saveProject)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedProjectName.isEmpty || duplicateProjectName)
            }
        }
        .rhythmEditor(width: 390)
    }

    private func saveProject() {
        guard !trimmedProjectName.isEmpty, !duplicateProjectName else { return }
        if let editingProject {
            editingProject.name = trimmedProjectName
        } else {
            let project = TaskProject(name: trimmedProjectName, personID: nil)
            context.insert(project)
            setSetting(Self.selectedProjectKey, to: project.id.uuidString)
        }
        if save() { showingProjectEditor = false }
    }

    private func undoDeletion(_ task: PlannerTask) -> some View {
        HStack(spacing: 8) {
            Text("Удалена задача «\(task.title)»")
                .foregroundStyle(palette.muted)
                .lineLimit(1)
            Button("Вернуть") { restoreDeletedTask(task) }
        }
    }

    private func addTaskRow(in stage: Stage) -> some View {
        let isVisible = hoveredColumn == stage || focusedField == .addTask(stage)
        return Button {
            composingIn = stage
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .opacity(isVisible ? 1 : 0.65)
                Text("Добавить задачу")
                    .opacity(isVisible ? 1 : 0)
            }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(palette.muted)
                .opacity(drag == nil ? 1 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .focused($focusedField, equals: .addTask(stage))
        .accessibilityLabel("Добавить задачу в «\(stage.rawValue)»")
    }

    private func composer(in stage: Stage) -> some View {
        HStack(spacing: 8) {
            TextField("Новая задача", text: $newTitle)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .newTask(stage))
                .onSubmit(addTask)
                .onExitCommand(perform: leaveComposer)
            Button("Добавить", action: addTask)
                .buttonStyle(.borderedProminent)
                .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Закрыть", systemImage: "xmark", action: leaveComposer)
                .labelStyle(.iconOnly)
        }
        .rhythmCard(padding: 8)
        .task { focusedField = .newTask(stage) }
    }

    private func addTask() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stage = composingIn, !title.isEmpty else { return }
        let order = orderedTasks(in: projectID).map(\.id)
        let task = PlannerTask(title: title, isDone: stage == .done, isBoardTask: true)
        task.isInProgress = stage == .inProgress
        task.projectID = projectID
        context.insert(task)
        setOrder(order + [task.id], in: projectID)
        if save() {
            newTitle = ""
            focusedField = .newTask(stage)
        }
    }

    private func leaveComposer() {
        if let stage = composingIn, focusedField == .newTask(stage) {
            focusedField = nil
        }
        composingIn = nil
        newTitle = ""
    }

    private func beginSubtask(_ task: PlannerTask) {
        expandedTasks.insert(task.id)
        subtaskFocus = (task.id, UUID())
    }

    private func titleControl(_ task: PlannerTask, completed: Bool) -> some View {
        Text(task.title)
            .font(.headline)
            .foregroundStyle(completed ? palette.muted : palette.foreground)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                TapGesture(count: 2)
                    .exclusively(before: TapGesture())
                    .onEnded { gesture in
                        switch gesture {
                        case .first: beginSubtask(task)
                        case .second: editingTask = task
                        }
                    }
            )
            .help("Открыть задачу. Двойной клик — добавить подзадачу")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { editingTask = task }
            .accessibilityAction(named: Text("Добавить подзадачу")) { beginSubtask(task) }
    }

    private func taskCard(_ task: PlannerTask, items: [ChecklistItem], cards: [PlannerTask], index: Int, stage: Stage) -> some View {
        let completed = stage == .done
        let expanded = expandedTasks.contains(task.id)
        let checked = items.filter(\.isDone).count

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    if subtaskFocus?.taskID == task.id { subtaskFocus = nil }
                    task.isDone.toggle()
                    save()
                } label: {
                    Image(systemName: completed ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(completed ? palette.accent : palette.foreground)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(RhythmPressStyle())
                .accessibilityLabel(completed ? "Вернуть в активные: \(task.title)" : "Выполнить: \(task.title)")

                titleControl(task, completed: completed)

                Button {
                    if subtaskFocus?.taskID == task.id { subtaskFocus = nil }
                    if expanded { expandedTasks.remove(task.id) }
                    else { expandedTasks.insert(task.id) }
                } label: {
                    HStack(spacing: 6) {
                        if !items.isEmpty {
                            Text("\(checked)/\(items.count)").monospacedDigit()
                        }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .fontWeight(.semibold)
                    }
                    .font(.caption)
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 30, minHeight: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RhythmPressStyle())
                .help(expanded ? "Свернуть подзадачи" : "Показать подзадачи")
                .accessibilityLabel(expanded ? "Свернуть подзадачи" : "Показать подзадачи")
                .accessibilityValue("\(checked) из \(items.count) выполнено")

                Menu {
                    Button("Открыть задачу", systemImage: "pencil") { editingTask = task }
                    Button("Добавить подзадачу", systemImage: "plus") { beginSubtask(task) }
                    ForEach(Stage.allCases.filter { $0 != stage }, id: \.self) { destination in
                        Button("Перенести в «\(destination.rawValue)»") { _ = move(task.id, to: destination) }
                    }
                    if !projects.isEmpty {
                        Menu("Перенести в проект") {
                            if task.projectID != nil {
                                Button("Без проекта") { moveToProject(task, projectID: nil) }
                            }
                            ForEach(projects.filter { $0.id != task.projectID }) { project in
                                Button(project.name) { moveToProject(task, projectID: project.id) }
                            }
                        }
                    }
                    Button("Удалить", systemImage: "trash", role: .destructive) { delete(task) }
                    if cards.count > 1 {
                        Divider()
                        Button("Переместить выше", systemImage: "arrow.up") {
                            if index > 0 { _ = move(task.id, to: stage, onto: cards[index - 1].id) }
                        }.disabled(index == 0)
                        Button("Переместить ниже", systemImage: "arrow.down") {
                            if index + 1 < cards.count { _ = move(task.id, to: stage, onto: cards[index + 1].id) }
                        }.disabled(index + 1 == cards.count)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Действия: \(task.title)")
            }

            if expanded {
                Divider()
                TaskChecklist(
                    taskID: task.id,
                    focusRequest: subtaskFocus?.taskID == task.id ? subtaskFocus?.request : nil
                )
                .padding(.leading, 4)
            }
        }
        .rhythmCard(padding: 12)
        .overlay {
            if dropTarget == task.id {
                RoundedRectangle(cornerRadius: palette.radius)
                    .strokeBorder(palette.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }

    private func delete(_ task: PlannerTask) {
        task.deletedAt = .now
        if save() {
            expandedTasks.remove(task.id)
            if subtaskFocus?.taskID == task.id { subtaskFocus = nil }
            deletedTasks.append(task)
        }
    }

    private func restoreDeletedTask(_ task: PlannerTask) {
        task.deletedAt = nil
        if save() { deletedTasks.removeAll { $0.id == task.id } }
    }

    private func moveToProject(_ task: PlannerTask, projectID destination: UUID?) {
        guard task.projectID != destination else { return }
        let destinationOrder = orderedTasks(in: destination).map(\.id)
        task.projectID = destination
        setOrder(destinationOrder + [task.id], in: destination)
        save()
    }

    private func orderedTasks(in projectID: UUID?) -> [PlannerTask] {
        let owned = tasks.filter {
            $0.isBoardTask == true && $0.personID == nil && $0.projectID == projectID && $0.deletedAt == nil
        }
        let key = orderKey(for: projectID)
        let storedOrder = settings.first { $0.key == key }?.value ?? ""
        let ids = storedOrder.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        var remaining = Dictionary(uniqueKeysWithValues: owned.map { ($0.id, $0) })
        let manual = ids.compactMap { remaining.removeValue(forKey: $0) }
        return manual + owned.filter { remaining[$0.id] != nil }
    }

    @discardableResult
    private func move(_ source: UUID, to stage: Stage, onto target: UUID? = nil) -> Bool {
        guard source != target else { return false }
        let ordered = orderedTasks(in: projectID)
        guard let task = ordered.first(where: { $0.id == source }) else { return false }
        var ids = ordered.map(\.id)
        if let target {
            guard let index = ids.firstIndex(of: target) else { return false }
            ids.removeAll { $0 == source }
            ids.insert(source, at: index)
        } else {
            ids.removeAll { $0 == source }
            ids.append(source)
        }
        task.isDone = stage == .done
        task.isInProgress = stage == .inProgress
        setOrder(ids, in: projectID)
        return save()
    }

    private func setOrder(_ ids: [UUID], in projectID: UUID?) {
        setSetting(orderKey(for: projectID), to: ids.map(\.uuidString).joined(separator: ","))
    }

    private func setSetting(_ key: String, to value: String) {
        if let setting = settings.first(where: { $0.key == key }) {
            setting.value = value
        } else {
            context.insert(PlannerSetting(key: key, value: value))
        }
    }

    @discardableResult
    private func save() -> Bool {
        do {
            try context.save()
            return true
        } catch {
            context.rollback()
            saveError = true
            return false
        }
    }
}

struct TaskChecklist: View {
    @Environment(\.modelContext) private var context
    @Environment(\.rhythmPalette) private var palette
    @Query private var items: [ChecklistItem]
    @State private var draft = ""
    @State private var saveError = false
    @FocusState private var draftFocused: Bool
    let taskID: UUID
    let focusRequest: UUID?

    init(taskID: UUID, focusRequest: UUID? = nil) {
        self.taskID = taskID
        self.focusRequest = focusRequest
        _items = Query(filter: #Predicate<ChecklistItem> { $0.taskID == taskID }, sort: \ChecklistItem.position)
    }

    var body: some View {
        let completed = items.filter(\.isDone)
        VStack(alignment: .leading, spacing: 8) {
            Text("Подзадачи").font(.subheadline.weight(.semibold))
            ForEach(items.filter { !$0.isDone }) { item in
                itemRow(item)
            }
            HStack(spacing: 8) {
                TextField("Новая подзадача", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($draftFocused)
                    .onSubmit(add)
                Button("Добавить подзадачу", systemImage: "plus", action: add)
                    .labelStyle(.iconOnly)
                    .help("Добавить подзадачу")
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !completed.isEmpty {
                Text("Выполнено · \(completed.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.muted)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 4)
                ForEach(completed) { item in
                    itemRow(item)
                }
            }
        }
        .onChange(of: focusRequest, initial: true) { _, request in
            if request != nil { draftFocused = true }
        }
        .alert("Не удалось сохранить подзадачу", isPresented: $saveError) {
            Button("Хорошо") {}
        }
    }

    private func itemRow(_ item: ChecklistItem) -> some View {
        Toggle(isOn: Binding(
            get: { item.isDone },
            set: { item.isDone = $0; _ = save() }
        )) {
            Text(item.title)
                .foregroundStyle(item.isDone ? palette.muted : palette.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func add() {
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let position = (items.last?.position ?? -1) + 1
        context.insert(ChecklistItem(taskID: taskID, title: title, position: position))
        if save() { draft = "" }
    }

    private func save() -> Bool {
        do {
            try context.save()
            return true
        } catch {
            context.rollback()
            saveError = true
            return false
        }
    }
}
