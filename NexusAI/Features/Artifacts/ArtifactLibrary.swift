import Charts
import SwiftUI
import SwiftStreamingMarkdown
import UniformTypeIdentifiers

struct ArtifactLibrary: View {
    @ObservedObject var model: WorkspaceModel
    @State private var items: [Artifact] = []
    @State private var query = ""
    @State private var selected: Artifact?
    @State private var failed = false
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        GlassSheet(title: Text("Artifacts")) {
            VStack(spacing: 12) {
                GlassTextField(symbol: "magnifyingglass") {
                    TextField("Search artifacts", text: $query)
                }
                let results = items.filter {
                    query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.label.localizedCaseInsensitiveContains(query)
                }
                if results.isEmpty {
                    Spacer()
                    Text(failed ? "Could not read conversation history" :
                         query.isEmpty ? "Completed replies and code will appear here" : "No matching artifacts")
                        .foregroundStyle(style.secondary).multilineTextAlignment(.center)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(results) { item in
                                Button { selected = item } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: item.kind.symbol).frame(width: 24)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title).workspaceFont(.body, weight: .medium).lineLimit(1)
                                            Text(verbatim: item.label + " · " + String(item.source.prefix(80)))
                                                .workspaceFont(.caption).foregroundStyle(style.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").foregroundStyle(style.secondary)
                                    }
                                    .padding(16).background { GlassCardSurface(selected: false) }
                                }
                                .buttonStyle(GlassPress())
                                .accessibilityIdentifier("artifactRow")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, style.gutter)
        }
        .onAppear(perform: load)
        .fullScreenCover(item: $selected, onDismiss: load) { ArtifactEditor(item: $0, model: model) }
    }

    private func load() {
        do {
            items = try model.conversations.flatMap { chat in
                try model.repository.messages(in: chat.id).reversed().flatMap { Artifact.extract($0, in: chat) }
            }
            failed = false
        } catch { failed = true }
    }
}

struct ArtifactEditor: View {
    let item: Artifact
    let model: WorkspaceModel
    @State private var source: String
    @State private var editing = false
    @State private var exporting = false
    @State private var confirmingDiscard = false
    @State private var errorText: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceStyle) private var style
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    init(item: Artifact, model: WorkspaceModel) {
        self.item = item
        self.model = model
        _source = State(initialValue: item.source)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                GlassIconButton(symbol: "xmark", label: "Close") {
                    if source == item.source { dismiss() } else { confirmingDiscard = true }
                }
                Text(item.title).lineLimit(1).workspaceFont(.headline, weight: .medium)
                Spacer()
                GlassIconButton(symbol: "square.and.arrow.up", label: "Export") { exporting = true }
                Button("Save") {
                    do { try model.saveArtifact(item, source: source); dismiss() }
                    catch { errorText = error.localizedDescription }
                }.disabled(source == item.source)
            }
            Picker("View", selection: $editing) {
                Text("Preview").tag(false)
                Text("Edit source").tag(true)
            }.pickerStyle(.segmented)
            if editing {
                TextEditor(text: $source)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .scrollContentBackground(.hidden)
                    .accessibilityIdentifier("artifactSource")
            } else {
                preview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if let errorText { Text(errorText).font(.footnote) }
        }
        .padding(16)
        .background { GlassBackground() }
        .foregroundStyle(style.text)
        .environment(\.colorScheme, style.dark ? .dark : .light)
        .confirmationDialog("Discard unsaved edits?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        }
        .fileExporter(isPresented: $exporting, document: ArtifactFile(data: Data(source.utf8)),
                      contentType: .data, defaultFilename: "Artifact." + fileExtension) { result in
            if case .failure(let error) = result { errorText = error.localizedDescription }
        }
    }

    private var fileExtension: String {
        switch item.kind {
        case .html: return "html"
        case .svg: return "svg"
        case .chart: return "json"
        case .mermaid: return "mmd"
        case .markdown: return "md"
        case .document: return "txt"
        case .code:
            let suffix = item.language
            return (1...12).contains(suffix.count) && suffix.allSatisfy({ $0.isLetter || $0.isNumber }) ? suffix : "txt"
        }
    }

    @ViewBuilder private var preview: some View {
        switch item.kind {
        case .html, .svg, .mermaid:
            ArtifactPreview(source: source, diagram: item.kind == .mermaid)
                .clipShape(RoundedRectangle(cornerRadius: 16))
        case .chart:
            if let points = ArtifactPoint.parse(source) {
                Chart(points.indices, id: \.self) { i in
                    BarMark(x: .value("Label", points[i].label), y: .value("Value", points[i].value))
                        .foregroundStyle(Color.teal)
                }.frame(height: 300).padding(.top, 24)
            } else {
                Text(verbatim: "Expected 1–200 points, e.g. [{\"label\":\"Jan\",\"value\":42}]")
            }
        case .markdown:
            ScrollView {
                MarkdownView(text: source, config: workspaceMarkdown(style, textScale: scale))
                    .safeMessageLinks()
            }
        case .code, .document:
            ScrollView {
                Text(verbatim: source).font(.system(.body, design: item.kind == .code ? .monospaced : .default))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct ArtifactFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw WorkspaceError.invalidArchive }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
