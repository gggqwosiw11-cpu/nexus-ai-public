import SwiftUI

struct GlassDrawer: View {
    @ObservedObject var model: WorkspaceModel
    let close: () -> Void
    let settings: () -> Void
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var textSize
    @FocusState private var searchFocused: Bool
    @State private var search = ""
    @State private var matches: [Conversation] = []
    @State private var projectID: UUID?
    @State private var archived = false
    @State private var editor: SidebarEditor?
    @State private var menu: SidebarItem?
    @State private var moveOptions = false
    @State private var afterMenu: (() -> Void)?
    @State private var revealed: UUID?
    @State private var pendingDelete: SidebarItem?
    @State private var exported: BackupDocument?
    @State private var exporting = false

    var body: some View {
        VStack(spacing: style.metric(9)) {
            header
                .padding(.bottom, style.metric(6))
            history
            Rectangle().fill(style.text.opacity(0.14))
                .frame(height: 1)
                .accessibilityHidden(true)
            GlassButton(title: "Settings", symbol: "gearshape") {
                searchFocused = false
                settings()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("workspaceSettings")
        }
        .padding(.horizontal, style.metric(10))
        .padding(.vertical, style.metric(8))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                if reduceTransparency {
                    style.drawer
                } else {
                    UIVisualEffectViewRepresentable(
                        style: style.dark ? .systemThinMaterialDark : .systemThinMaterialLight,
                        radius: 0
                    )
                    style.drawer.opacity(style.dark ? 0.32 : 0.18)
                }
            }
            .ignoresSafeArea(edges: .vertical)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .task(id: search) {
            guard !search.isEmpty else { matches = []; return }
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            matches = model.search(search)
        }
        .onChange(of: model.conversations) { _ in
            if !search.isEmpty { matches = model.search(search) }
        }
        .sheet(item: $editor) { SidebarEditorView(selection: $0, model: model) }
        .sheet(item: $menu, onDismiss: runMenuAction) { item in itemMenu(item) }
        .confirmationDialog("Delete this item?", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingDelete) { item in
            Button("Delete", role: .destructive) { delete(item) }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { item in
            if case .project = item { Text("Its conversations will return to unassigned history.") }
        }
        .fileExporter(isPresented: $exporting, document: exported, contentType: .json, defaultFilename: "Nexus Conversation") {
            if case .failure(let error) = $0 { model.report(error) }
        }
    }

    private var header: some View {
        HStack(spacing: style.metric(8)) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: style.metric(22), weight: .light))
                .frame(width: style.metric(38), height: style.metric(38))
                .background { GlassSurface(material: .clear, radius: style.metric(13)) }
                .accessibilityHidden(true)
            drawerTitle
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .layoutPriority(1)
            Spacer(minLength: 0)
            GlassIconButton(symbol: "xmark", label: "Close workspace", action: close)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded {
            if $0.translation.width < -60, abs($0.translation.height) < 70 { close() }
        })
    }

    private var drawerTitle: some View {
        Text("Workspace")
            .workspaceFont(.callout, weight: .semibold)
            .accessibilityAddTraits(.isHeader)
    }

    private var actions: some View {
        HStack(spacing: style.metric(8)) {
            newConversationButton
            newProjectButton
        }
    }

    private var newConversationButton: some View {
        Button {
            model.newConversation(project: projectID)
            close()
        } label: {
            HStack(spacing: style.metric(6)) {
                Image(systemName: "square.and.pencil").accessibilityHidden(true)
                Text("New conversation")
                    .lineLimit(textSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.8)
                    .layoutPriority(1)
            }
            .workspaceFont(.footnote, weight: .semibold)
            .padding(.horizontal, style.metric(8))
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: style.control, alignment: .leading)
            .foregroundStyle(style.background)
            .background { GlassContour(radius: style.metric(12)).fill(style.text) }
            .contentShape(GlassContour(radius: style.metric(12)))
        }
        .buttonStyle(GlassPress())
        .accessibilityIdentifier("workspaceNewConversation")
    }

    private var newProjectButton: some View {
        GlassIconButton(symbol: "folder.badge.plus", label: "New project") {
            searchFocused = false
            editor = .project(nil)
        }
        .accessibilityIdentifier("newProject")
    }

    private var searchField: some View {
        HStack(spacing: style.metric(8)) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(style.secondary)
                .accessibilityHidden(true)
            TextField("Search conversations", text: $search, prompt: Text("Search conversations").foregroundColor(style.secondary))
                .autocorrectionDisabled()
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityIdentifier("historySearch")
            if !search.isEmpty {
                GlassIconButton(symbol: "xmark", label: "Clear search") { search = "" }
            }
        }
        .workspaceFont(.footnote)
        .padding(.horizontal, style.metric(10))
        .frame(minHeight: style.control)
        .background { GlassSurface(material: .clear, radius: style.metric(12)) }
    }

    private var history: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                actions
                searchField.padding(.top, style.metric(5)).padding(.bottom, style.metric(7))
                if search.isEmpty { projectsAndHistoryHeader }
                ForEach(HistoryPeriod.allCases, id: \.self) { period in
                    let rows = visible.filter { HistoryPeriod.period(for: $0.modified) == period }
                    if !rows.isEmpty {
                        sectionLabel(period.title)
                        ForEach(rows) { conversation in conversationRow(conversation) }
                    }
                }
                if visible.isEmpty {
                    Text(LocalizedStringKey(search.isEmpty ? "No conversations" : "No results"))
                        .workspaceFont(.footnote).foregroundStyle(style.secondary)
                        .accessibilityIdentifier("historyEmpty")
                        .padding(.horizontal, 6)
                        .padding(.vertical, 8)
                }
            }
            .padding(.vertical, 3)
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("workspaceHistory")
    }

    @ViewBuilder private var projectsAndHistoryHeader: some View {
        sectionLabel("Projects")
        projectRow(Text("All conversations"), symbol: "bag", selected: projectID == nil) { projectID = nil }
        ForEach(model.projects) { project in
            HStack(spacing: 3) {
                projectRow(Text(project.name), symbol: "folder", selected: projectID == project.id) { projectID = project.id }
                GlassIconButton(symbol: "ellipsis", label: "Project options") { showMenu(.project(project)) }
            }
            .simultaneousGesture(LongPressGesture().onEnded { _ in showMenu(.project(project)) })
        }
        sectionLabel(archived ? "Archived" : "Recent sessions").padding(.top, style.metric(9))
        projectRow(archived ? Text("Show active history") : Text("Show archived history"), symbol: "archivebox", selected: false) {
            archived.toggle()
        }
    }

    private var visible: [Conversation] {
        let source = search.isEmpty ? model.conversations : matches
        return source.filter { $0.archived == archived && (projectID == nil || $0.projectID == projectID) }
    }

    private func sectionLabel(_ label: LocalizedStringKey) -> some View {
        Text(label).tracking(0.65).workspaceFont(.caption, weight: .semibold)
            .foregroundStyle(style.secondary).padding(.leading, 6).padding(.vertical, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func projectRow(_ label: Text, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { label } icon: { Image(systemName: symbol) }
                .workspaceFont(.footnote)
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: style.control, alignment: .leading)
                .background { if selected { GlassCardSurface(radius: style.controlRadius, selected: true) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(GlassPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func conversationRow(_ conversation: Conversation) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Button {
                    model.open(conversation)
                    close()
                } label: {
                    HStack(spacing: 8) {
                        ProviderBadge(provider: conversation.provider, custom: conversation.isCustom)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(conversation.title).workspaceFont(.subheadline, weight: .medium).lineLimit(1)
                            Text(conversation.routeName).workspaceFont(.caption2).foregroundStyle(style.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 47, alignment: .leading)
                    .padding(.leading, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPress())
                GlassIconButton(symbol: "ellipsis", label: "Conversation options") { showMenu(.conversation(conversation)) }
            }
            .background {
                GlassCardSurface(radius: style.controlRadius, selected: model.activeConversation?.id == conversation.id)
            }
            .simultaneousGesture(LongPressGesture().onEnded { _ in showMenu(.conversation(conversation)) })
            .simultaneousGesture(DragGesture(minimumDistance: 22).onEnded {
                let movement = $0.translation
                guard abs(movement.width) > abs(movement.height) * 1.6 else { return }
                withAnimation(reduceMotion ? nil : GlassTokens.motion) {
                    if movement.width < -32 { revealed = conversation.id }
                    else if movement.width > 32 { revealed = nil }
                }
            })
            if revealed == conversation.id {
                HStack(spacing: 8) {
                    GlassButton(title: archiveTitle(conversation), symbol: "archivebox") { toggleArchive(conversation) }
                    GlassButton(title: "Delete", symbol: "trash") { pendingDelete = .conversation(conversation) }
                        .disabled(model.activeGeneration == conversation.id)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private func itemMenu(_ item: SidebarItem) -> some View {
        GlassContextMenu(title: Text(item.title)) {
            switch item {
            case .conversation(let conversation):
                GlassActionRow(title: "Rename", symbol: "pencil") { dismissMenu { editor = .rename(conversation) } }
                GlassDivider()
                GlassActionRow(title: archiveTitle(conversation), symbol: "archivebox") { dismissMenu { toggleArchive(conversation) } }
                GlassDivider()
                GlassActionRow(title: "Move to project", symbol: "folder") {
                    withAnimation(reduceMotion ? nil : GlassTokens.motion) { moveOptions.toggle() }
                }
                if moveOptions {
                    projectRow(Text("Unassigned"), symbol: "tray", selected: conversation.projectID == nil) {
                        dismissMenu { move(conversation, to: nil) }
                    }
                    ForEach(model.projects) { project in
                        projectRow(Text(project.name), symbol: "folder", selected: conversation.projectID == project.id) {
                            dismissMenu { move(conversation, to: project.id) }
                        }
                    }
                }
                GlassDivider()
                GlassActionRow(title: "Export conversation", symbol: "square.and.arrow.up") {
                    dismissMenu {
                        do {
                            exported = BackupDocument(data: try model.repository.export(conversationID: conversation.id))
                            exporting = true
                        } catch { model.report(error) }
                    }
                }
                GlassDivider()
                GlassActionRow(title: "Delete", symbol: "trash", destructive: true) { dismissMenu { pendingDelete = item } }
                    .disabled(model.activeGeneration == conversation.id)
            case .project(let project):
                GlassActionRow(title: "Edit project", symbol: "pencil") { dismissMenu { editor = .project(project) } }
                GlassDivider()
                GlassActionRow(title: "Delete project", symbol: "trash", destructive: true) { dismissMenu { pendingDelete = item } }
            }
        }
    }

    private func showMenu(_ item: SidebarItem) {
        searchFocused = false
        moveOptions = false
        menu = item
    }

    private func dismissMenu(_ action: @escaping () -> Void) {
        afterMenu = action
        menu = nil
    }

    private func runMenuAction() {
        let action = afterMenu
        afterMenu = nil
        action?()
    }

    private func archiveTitle(_ conversation: Conversation) -> LocalizedStringKey {
        conversation.archived ? "Restore" : "Archive"
    }

    private func move(_ conversation: Conversation, to projectID: UUID?) {
        var updated = model.conversations.first { $0.id == conversation.id } ?? conversation
        updated.projectID = projectID
        model.update(updated)
    }

    private func toggleArchive(_ conversation: Conversation) {
        var updated = model.conversations.first { $0.id == conversation.id } ?? conversation
        updated.archived.toggle()
        revealed = nil
        model.update(updated)
    }

    private func delete(_ item: SidebarItem) {
        switch item {
        case .conversation(let conversation): model.delete(conversation)
        case .project(let project):
            model.delete(project)
            if projectID == project.id { projectID = nil }
        }
        pendingDelete = nil
    }
}

private enum SidebarItem: Identifiable {
    case conversation(Conversation), project(Project)

    var id: UUID {
        switch self {
        case .conversation(let item): return item.id
        case .project(let item): return item.id
        }
    }

    var title: String {
        switch self {
        case .conversation(let item): return item.title
        case .project(let item): return item.name
        }
    }
}

private enum HistoryPeriod: CaseIterable {
    case today, yesterday, week, older

    static func period(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> Self {
        let start = calendar.startOfDay(for: now)
        if date >= start { return .today }
        if calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: start) ?? start) { return .yesterday }
        if let threshold = calendar.date(byAdding: .day, value: -7, to: start), date >= threshold { return .week }
        return .older
    }

    var title: LocalizedStringKey {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .week: return "Previous 7 days"
        case .older: return "Older"
        }
    }
}

private enum SidebarEditor: Identifiable {
    case rename(Conversation)
    case project(Project?)

    var id: String {
        switch self {
        case .rename(let conversation): return conversation.id.uuidString
        case .project(let project): return project?.id.uuidString ?? "newProject"
        }
    }
}

private struct SidebarEditorView: View {
    let selection: SidebarEditor
    let model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceStyle) private var style
    @State private var name: String
    @State private var instructions: String

    init(selection: SidebarEditor, model: WorkspaceModel) {
        self.selection = selection
        self.model = model
        switch selection {
        case .rename(let conversation):
            _name = State(initialValue: conversation.title)
            _instructions = State(initialValue: "")
        case .project(let project):
            _name = State(initialValue: project?.name ?? "")
            _instructions = State(initialValue: project?.instructions ?? "")
        }
    }

    private var title: LocalizedStringKey {
        switch selection {
        case .rename: return "Rename conversation"
        case .project(nil): return "New project"
        case .project: return "Edit project"
        }
    }

    var body: some View {
        GlassSheet(title: Text(title), dismissLabel: "Cancel") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    GlassTextField(symbol: "pencil") {
                        TextField("Name", text: $name, prompt: Text("Name").foregroundColor(style.secondary))
                            .accessibilityIdentifier("editorName")
                    }
                    if case .project = selection {
                        GlassTextField(symbol: "text.alignleft") {
                            TextField("Optional instructions", text: $instructions,
                                      prompt: Text("Optional instructions").foregroundColor(style.secondary), axis: .vertical)
                                .lineLimit(3...8)
                                .padding(.vertical, 9)
                        }
                    }
                    GlassButton(title: "Save", symbol: "checkmark", prominent: true, action: save)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("editorSave")
                }
                .padding(.horizontal, style.gutter)
                .padding(.vertical, 12)
            }
        }
    }

    private func save() {
        let value = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        switch selection {
        case .rename(let conversation):
            var updated = model.conversations.first { $0.id == conversation.id } ?? conversation
            updated.title = value
            model.update(updated)
        case .project(let project):
            var updated = project ?? Project(name: value)
            updated.name = value
            updated.instructions = instructions
            model.save(updated)
        }
        dismiss()
    }
}
