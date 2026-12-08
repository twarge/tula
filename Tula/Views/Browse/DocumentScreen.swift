import ERPNextKit
import SwiftUI

/// Generic read-only form view for any document: the DocType's flat field
/// list is parsed into tabs → sections → columns (`FormLayout`) and rendered
/// with the field registry — the native equivalent of Desk's form renderer.
struct DocumentScreen: View {
    let doctype: String
    let name: String

    @Environment(AppModel.self) private var model
    @State private var state: LoadState<Loaded> = .loading
    @State private var lastUpdated: Date?
    @State private var refreshToken = 0
    /// Non-nil while a W3 edit is in progress; auto-refresh pauses so the
    /// draft's `modified` token (the optimistic lock) stays coherent.
    @State private var editSession: EditSession?
    /// While amending, the unsaved copy the form shows and `editSession`
    /// edits — Desk's amend, in place rather than in a sheet. Save inserts
    /// it as a new draft and opens that.
    @State private var amendment: Document?
    /// The TULA_EDIT_PREVIEW hook fires once per screen, so a save or
    /// discard lands back in read mode like a normal launch.
    @State private var didPreviewEdit = false

    struct Loaded {
        var meta: DocTypeMeta
        var childMetas: [String: DocTypeMeta]
        var gridColumns: [String: [GridColumn]]
        var document: Document
        var periphery: DocumentPeriphery
    }

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't Load Document", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                }
            case .loaded(let loaded):
                VStack(spacing: 0) {
                    PeripheryBar(
                        periphery: loaded.periphery, documentName: name,
                        actions: DocumentAction.actions(
                            doctype: doctype, name: name, webBase: model.webBaseURL),
                        doctype: doctype,
                        documentRaw: loaded.document.raw,
                        isEditing: editSession != nil,
                        onEdit: EditSession.isEditable(
                            meta: loaded.meta,
                            docstatus: loaded.periphery.docstatus ?? 0)
                            ? { startEditing(loaded) } : nil,
                        onAmend: { startAmending(loaded) },
                        onMutate: { refreshToken += 1 })
                    if let session = editSession {
                        EditingBar(
                            session: session,
                            title: amendment == nil ? "Editing" : "Amending \(name) · Not Saved",
                            onSave: { save(session, loaded) },
                            onDiscard: {
                                editSession = nil
                                amendment = nil
                            },
                            onReload: {
                                editSession = nil
                                refreshToken += 1
                            })
                    }
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                // An amendment is a new document: no dashboard,
                                // comments, or activity of its own yet.
                                DocumentFormView(
                                    meta: loaded.meta, childMetas: loaded.childMetas,
                                    document: amendment ?? loaded.document,
                                    gridColumns: loaded.gridColumns,
                                    dashboard: amendment != nil
                                        || loaded.periphery.connections.isEmpty
                                            && loaded.periphery.stats.isEmpty
                                            && loaded.periphery.reportLinks.isEmpty
                                        ? nil
                                        : DashboardTabView(
                                            periphery: loaded.periphery, documentName: name))
                                if amendment == nil {
                                    PeripheryTrailingSections(
                                        periphery: loaded.periphery, documentName: name,
                                        doctype: doctype,
                                        onMutate: { refreshToken += 1 })
                                }
                            }
                            .padding()
                            .frame(maxWidth: 900, alignment: .leading)
                            .frame(maxWidth: .infinity)
                        }
                        .refreshable { await load() }
                        .environment(\.formScroll, scroll)
                    }
                }
                .environment(\.editSession, editSession)
            }
        }
        .navigationTitle(title)
        .toolbar {
            SearchToolbar()
            WriteGateToolbar()
            PrintToolbar(doctype: doctype, name: name)
            OpenInDeskToolbar(
                route: .document(doctype: doctype, name: name), placement: .demotedAction)
            RefreshToolbar(lastUpdated: lastUpdated, placement: .demotedAction) {
                refreshToken += 1
            }
        }
        .autoRefresh(signalDoctype: doctype) {
            if editSession == nil { refreshToken += 1 }
        }
        .task(id: "\(model.sourceGeneration)-\(doctype)-\(name)-\(refreshToken)") {
            if case .loading = state,
                let cached: (value: Loaded, savedAt: Date) = model.cache.screen(cacheKey) {
                state = .loaded(cached.value)
                lastUpdated = cached.savedAt
            }
            await load()
        }
    }

    private var cacheKey: String {
        "doc|\(model.sourceGeneration)|\(doctype)|\(name)"
    }

    private func startEditing(_ loaded: Loaded) {
        // The TULA_EDIT_PREVIEW hook treats the document as a draft so every
        // editor is visible; purely local UI — saving still needs the gate.
        let preview = ProcessInfo.processInfo.environment["TULA_EDIT_PREVIEW"] == "1"
        let session = EditSession(document: loaded.document, docstatus: preview ? 0 : nil)
        if let writeSession = model.writeSession {
            let doctype = doctype
            let name = name
            session.uploadFile = { fileName, data in
                try await writeSession.uploadForField(
                    fileName: fileName, data: data, doctype: doctype, name: name)
            }
        }
        editSession = session
    }

    /// Desk's Amend: the cancelled document's copy, carrying
    /// `amended_from`, opens as an unsaved draft in this form.
    private func startAmending(_ loaded: Loaded) {
        var raw = WriteSession.draftCopy(
            of: loaded.document.raw, doctype: doctype, amendedFrom: name)
        raw["doctype"] = .string(doctype)
        raw["docstatus"] = .int(0)
        let copy = Document(raw: raw)
        amendment = copy
        editSession = EditSession(document: copy, docstatus: 0)
    }

    private func save(_ session: EditSession, _ loaded: Loaded) {
        guard let writeSession = model.writeSession else {
            session.error = "Writes are locked — open the lock in the toolbar first."
            return
        }
        // Desk drops blank table lines before every save, in the form as
        // well as in what it sends.
        let cleaned = loaded.meta.removingEmptyRows(
            from: session.draft, childMetas: loaded.childMetas)
        if cleaned != session.draft { session.draft = cleaned }
        session.isSaving = true
        session.error = nil
        Task {
            defer { session.isSaving = false }
            do {
                var draft = cleaned
                draft["doctype"] = .string(doctype)
                if amendment != nil {
                    let created = try await writeSession.insert(documentRaw: draft)
                    editSession = nil
                    amendment = nil
                    model.pendingRoute = .document(doctype: doctype, name: created)
                    return
                }
                try await writeSession.save(
                    documentRaw: draft, submitted: session.docstatus == 1)
                editSession = nil
                refreshToken += 1
            } catch let error as ERPNextError where error.isTimestampMismatch {
                session.conflict = true
            } catch {
                session.error = error.localizedDescription
            }
        }
    }

    private var title: String {
        if amendment != nil { return "New \(doctype)" }
        if case .loaded(let loaded) = state {
            return loaded.document.title(using: loaded.meta)
        }
        return name
    }

    private func load() async {
        // An edit in progress pins the screen: refreshing would advance the
        // cached modified token underneath the draft.
        guard editSession == nil else { return }
        if case .loaded = state {
            // Silent refresh: keep content on screen.
        } else {
            state = .loading
        }
        do {
            let bundle = try await model.cache.metaBundle(
                for: doctype, using: model.dataSource)
            guard let meta = bundle.metas.first else {
                throw ERPNextError(message: "No metadata for \(doctype)")
            }
            let document = try await model.dataSource.document(doctype, name: name)
            let childMetas = bundle.childMetas
            var periphery = await DocumentPeriphery.load(
                doctype: doctype, name: name, meta: meta, document: document,
                using: model.dataSource)
            if let workflow = await model.cache.workflow(
                for: doctype, using: model.dataSource) {
                let workflowState =
                    document.raw[workflow.stateField]?.nonEmptyString ?? ""
                periphery.workflowState = workflowState
                periphery.workflowActions = workflow.actions(fromState: workflowState)
            }
            let loaded = Loaded(
                meta: meta, childMetas: childMetas, gridColumns: bundle.gridColumns,
                document: document, periphery: periphery)
            state = .loaded(loaded)
            lastUpdated = Date()
            model.cache.setScreen(cacheKey, loaded)
            // Verification hook: TULA_EDIT_PREVIEW=1 opens the edit UI
            // without a write session (Save stays locked).
            if ProcessInfo.processInfo.environment["TULA_EDIT_PREVIEW"] == "1",
                editSession == nil, !didPreviewEdit {
                didPreviewEdit = true
                startEditing(loaded)
            }
            // Screenshot hook: a cancelled document opens amended, unsaved.
            if ScreenshotMode.amends, loaded.periphery.docstatus == 2,
                editSession == nil, !didPreviewEdit {
                didPreviewEdit = true
                startAmending(loaded)
            }
        } catch {
            // Keep cached content when a refresh fails; only surface errors
            // when the screen is empty.
            if case .loaded = state {} else {
                state = .failed(error.localizedDescription)
            }
        }
    }
}

/// The strip shown while editing: save/discard, inline errors, and the
/// conflict banner for the optimistic-lock case (draft lost in v1, per the
/// write map).
private struct EditingBar: View {
    let session: EditSession
    var title = "Editing"
    let onSave: () -> Void
    let onDiscard: () -> Void
    let onReload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if session.conflict {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("This document changed on the server while you were editing. Reload to see the latest version — this draft can't be saved.")
                        .font(.callout)
                    Spacer()
                    Button("Reload", action: onReload)
                        .buttonStyle(.borderedProminent)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "pencil.circle.fill")
                        .foregroundStyle(.orange)
                    Text(title)
                        .font(.callout.weight(.semibold))
                    if let error = session.error {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("Discard", action: onDiscard)
                        .disabled(session.isSaving)
                    Button(action: onSave) {
                        if session.isSaving {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Save")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.isSaving)
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.08))
    }
}

/// The reusable form body: tabs → sections → columns → fields. Used by
/// `DocumentScreen` for top-level documents and by the child-row detail
/// sheet for table rows.
struct DocumentFormView<DashboardContent: View>: View {
    let meta: DocTypeMeta
    let childMetas: [String: DocTypeMeta]
    let document: Document
    let gridColumns: [String: [GridColumn]]
    /// Desk tucks the form dashboard in as the second tab; the screen passes
    /// it here so the tab strip can host it (nil for child-row sheets).
    let dashboard: DashboardContent?
    private let layout: FormLayout
    private let evaluator: DependsOnEvaluator

    /// Synthetic tab id for the injected Dashboard tab (real tabs are 0…n).
    private static var dashboardTabID: Int { -1 }

    @State private var selectedTab = 0

    init(
        meta: DocTypeMeta, childMetas: [String: DocTypeMeta], document: Document,
        gridColumns: [String: [GridColumn]] = [:], dashboard: DashboardContent?
    ) {
        self.meta = meta
        self.childMetas = childMetas
        self.document = document
        self.gridColumns = gridColumns
        self.dashboard = dashboard
        self.layout = FormLayout.parse(meta)
        self.evaluator = DependsOnEvaluator(document: document)
    }

    @Environment(\.editSession) private var editSession

    var body: some View {
        // Desk evaluates depends_on on tabs and sections too. While editing,
        // the evaluator follows the draft so conditional layout reacts live.
        let evaluator = editSession?.evaluator ?? self.evaluator
        let visibleTabs = layout.tabs.filter { evaluator.isVisible($0.breakField?.dependsOn) }

        let showsTabs = visibleTabs.count > 1 || dashboard != nil

        VStack(alignment: .leading, spacing: 16) {
            #if os(macOS)
                if showsTabs {
                    // A segmented control doesn't compress: wider than the
                    // form, it would push the whole form past both edges.
                    ViewThatFits(in: .horizontal) {
                        tabPicker(visibleTabs).pickerStyle(.segmented)
                        tabPicker(visibleTabs).pickerStyle(.menu).fixedSize()
                    }
                }
            #endif

            if selectedTab == Self.dashboardTabID, let dashboard {
                dashboard
            } else {
                let tab = visibleTabs.first { $0.id == selectedTab } ?? visibleTabs.first
                if let tab {
                    ForEach(cards(for: tab, evaluator: evaluator)) { card in
                        FormCardView(
                            card: card, doctype: meta.name, childMetas: childMetas,
                            document: document, gridColumns: gridColumns)
                    }
                }
            }
        }
        #if !os(macOS)
            .toolbar {
                if showsTabs {
                    tabToolbar(visibleTabs)
                }
            }
        #endif
    }

    private func tabPicker(_ visibleTabs: [FormLayout.Tab]) -> some View {
        Picker("Tab", selection: $selectedTab) {
            if let first = visibleTabs.first {
                Text(first.label).tag(first.id)
            }
            if dashboard != nil {
                Text("Dashboard").tag(Self.dashboardTabID)
            }
            ForEach(Array(visibleTabs.dropFirst())) { tab in
                Text(tab.label).tag(tab.id)
            }
        }
        .labelsHidden()
    }

    #if !os(macOS)
        /// iOS puts the tab strip in the navigation bar's centre (of the
        /// document screen, or of the child-row sheet's own stack) rather
        /// than atop the scrolling form.
        @ToolbarContentBuilder
        private func tabToolbar(_ visibleTabs: [FormLayout.Tab]) -> some ToolbarContent {
            let item = ToolbarItem(placement: .principal) {
                tabPicker(visibleTabs).pickerStyle(.segmented)
            }
            #if os(iOS)
                if #available(iOS 27.1, *) {
                    // Left automatic, a segmented control may be inferred
                    // horizontal-only and hidden when the iPhone Duo's
                    // vertical bar is the only bar — stranding the other tabs.
                    item.axisBehavior(.verticalPreferred)
                } else {
                    item
                }
            #else
                item
            #endif
        }
    #endif

    /// Desk renders an unlabeled Section Break as a layout break *inside*
    /// the current visual block — only labeled sections start a new one.
    /// Group sections into cards accordingly, so e.g. a taxes grid and its
    /// totals stay inside the "Taxes and Charges" card instead of splitting
    /// into separate boxes.
    private func cards(for tab: FormLayout.Tab, evaluator: DependsOnEvaluator) -> [FormCard] {
        var cards: [FormCard] = []
        for section in tab.sections {
            guard evaluator.isVisible(section.breakField?.dependsOn),
                let prepared = prepare(section, evaluator: evaluator)
            else { continue }
            if prepared.label != nil || cards.isEmpty {
                cards.append(FormCard(label: prepared.label, sections: [prepared]))
            } else {
                cards[cards.count - 1].sections.append(prepared)
            }
        }
        return cards
    }

    /// Applies field-level visibility once, so cards with nothing to show
    /// are dropped entirely.
    private func prepare(
        _ section: FormLayout.Section, evaluator: DependsOnEvaluator
    ) -> PreparedSection? {
        let columns = section.columns
            .map { $0.filter { isFieldVisible($0, evaluator: evaluator) } }
            .filter { !$0.isEmpty }
        let tables = section.tables.filter { evaluator.isVisible($0.dependsOn) }
        guard !columns.isEmpty || !tables.isEmpty else { return nil }
        return PreparedSection(
            id: section.id, label: section.label, columns: columns, tables: tables)
    }

    private func isFieldVisible(_ field: DocField, evaluator: DependsOnEvaluator) -> Bool {
        evaluator.isVisible(field.dependsOn) && !isRedundantBaseTwin(field)
    }

    /// ERPNext convention: `base_*` fields duplicate their twin in company
    /// currency. Desk hides them when the document is already in company
    /// currency (conversion rate 1); mirror that.
    private func isRedundantBaseTwin(_ field: DocField) -> Bool {
        guard field.fieldname.hasPrefix("base_") else { return false }
        let twin = String(field.fieldname.dropFirst("base_".count))
        guard meta.field(named: twin) != nil else { return false }
        let raw = editSession?.draft ?? document.raw
        return (raw["conversion_rate"]?.doubleValue ?? 1) == 1
    }
}

/// A section with visibility already applied.
private struct PreparedSection: Identifiable {
    let id: Int
    var label: String?
    var columns: [[DocField]]
    var tables: [DocField]
}

/// One visual block: a labeled section plus any unlabeled sections that
/// follow it.
private struct FormCard: Identifiable {
    var id: Int { sections.first?.id ?? -1 }
    var label: String?
    var sections: [PreparedSection]
}

private struct FormCardView: View {
    let card: FormCard
    let doctype: String
    let childMetas: [String: DocTypeMeta]
    let document: Document
    let gridColumns: [String: [GridColumn]]

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(card.sections) { section in
                    FormSectionContent(
                        section: section, cardLabel: card.label, doctype: doctype,
                        childMetas: childMetas, document: document,
                        gridColumns: gridColumns)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            if let label = card.label {
                Text(label)
                    .font(.headline)
                    .padding(.bottom, 2)
            }
        }
    }
}

private struct FormSectionContent: View {
    let section: PreparedSection
    let cardLabel: String?
    /// The DocType this form renders — the parent of its tables' rows.
    let doctype: String
    let childMetas: [String: DocTypeMeta]
    let document: Document
    let gridColumns: [String: [GridColumn]]

    @Environment(\.editSession) private var editSession

    #if !os(macOS)
        @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !section.columns.isEmpty {
                columnsView(section.columns)
            }
            ForEach(section.tables) { tableField in
                childTable(for: tableField)
            }
        }
    }

    @ViewBuilder
    private func columnsView(_ columns: [[DocField]]) -> some View {
        if stackColumns {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    fieldStack(column)
                }
            }
        } else {
            HStack(alignment: .top, spacing: 24) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    fieldStack(column)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var stackColumns: Bool {
        #if os(macOS)
            return false
        #else
            return sizeClass == .compact
        #endif
    }

    private func fieldStack(_ fields: [DocField]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(fields) { field in
                FieldRow(field: field, document: document, childMetas: childMetas)
            }
        }
    }

    @ViewBuilder
    private func childTable(for tableField: DocField) -> some View {
        let rows = editSession.map { session in
            (session.draft[tableField.fieldname]?.arrayValue ?? [])
                .compactMap { $0.objectValue.map(Document.init(raw:)) }
        } ?? document.childRows(for: tableField)
        if let childDoctype = tableField.options,
            let childMeta = childMetas[childDoctype],
            !rows.isEmpty || editSession != nil {
            ChildTableView(
                title: tableField.label == cardLabel ? nil : tableField.label,
                meta: childMeta, rows: rows,
                parentValues: editSession?.draft ?? document.raw,
                serverColumns: gridColumns[childDoctype],
                editFieldname: editSession == nil ? nil : tableField.fieldname,
                allowsRowChanges: editSession?.allowsRowChanges(in: tableField) ?? false,
                parentDoctype: doctype)
        }
    }
}

/// One form field, laid out the way Desk does it: checkboxes render as
/// `☑ Label` on a single line (box before text, always shown even when
/// unchecked); every other field puts the label on its own line with the
/// value beneath it.
private struct FieldRow: View {
    let field: DocField
    let document: Document
    /// Resolves a Table MultiSelect's child DocType.
    let childMetas: [String: DocTypeMeta]

    @Environment(AppModel.self) private var model
    @Environment(\.editSession) private var editSession

    /// Draft values win while editing so even read-only fields stay
    /// consistent with the edit in progress.
    private var effectiveRaw: [String: FrappeValue] {
        editSession?.draft ?? document.raw
    }

    var body: some View {
        if let session = editSession, session.isEditable(field) {
            editorRow(session)
        } else if field.fieldtype == .check {
            HStack(spacing: 6) {
                FieldValueView(
                    fieldname: field.fieldname,
                    fieldtype: .check,
                    value: effectiveRaw[field.fieldname] ?? .int(0))
                Text(field.label)
            }
        } else if field.isScanBarcodeField {
            // Desk shows a barcode-scan input here; keep the affordance for
            // visual parity, inert in a read-only client.
            VStack(alignment: .leading, spacing: 3) {
                Text(field.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Image(systemName: "barcode.viewfinder")
                    Text(field.label)
                    Spacer()
                }
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: 320)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
            .help("Barcode scanning isn't available in a read-only client")
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Text(field.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if field.fieldtype == .tableMultiSelect {
                    multiSelect(editing: nil)
                } else if let value = effectiveRaw[field.fieldname], !value.isNull {
                    FieldValueView(
                        fieldname: field.fieldname,
                        fieldtype: field.fieldtype,
                        options: field.options,
                        value: value,
                        currencyCode: ValueFormatting.currencyCode(
                            options: field.fieldtype == .currency ? field.options : nil,
                            rowValues: effectiveRaw,
                            fallback: model.fallbackCurrencyCode),
                        precision: field.precision,
                        rowValues: effectiveRaw)
                        .fontWeight(field.bold ? .semibold : .regular)
                } else {
                    // Desk shows empty fields as blank inputs, not gaps —
                    // keep the field visible and reserve its value line.
                    Text(verbatim: " ")
                }
            }
        }
    }

    @ViewBuilder
    private func editorRow(_ session: EditSession) -> some View {
        if field.fieldtype == .check {
            // The Toggle carries its own label, matching the ☑-before-label
            // layout of the display path.
            EditableFieldView(field: field, session: session)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 2) {
                    Text(field.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if session.isMandatory(field) {
                        Text("*")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                if field.fieldtype == .tableMultiSelect {
                    multiSelect(editing: session)
                } else {
                    EditableFieldView(field: field, session: session)
                }
            }
        }
    }

    /// Desk's pill input for Table MultiSelect; blank when the child DocType
    /// (or its Link field) didn't come with the bundle.
    @ViewBuilder
    private func multiSelect(editing session: EditSession?) -> some View {
        if let childMeta = field.options.flatMap({ childMetas[$0] }),
            let linkField = childMeta.multiSelectLinkField {
            MultiSelectField(
                field: field, childMeta: childMeta, linkField: linkField,
                rows: effectiveRaw[field.fieldname]?.arrayValue ?? [], session: session)
        } else {
            Text(verbatim: " ")
        }
    }
}

extension DocumentFormView where DashboardContent == EmptyView {
    /// Plain form body without a Dashboard tab (child-row detail sheets).
    init(
        meta: DocTypeMeta, childMetas: [String: DocTypeMeta], document: Document,
        gridColumns: [String: [GridColumn]] = [:]
    ) {
        self.init(
            meta: meta, childMetas: childMetas, document: document,
            gridColumns: gridColumns, dashboard: nil)
    }
}
