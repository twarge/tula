import ERPNextKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Route? = RootView.initialScreens.selection

    /// The screen to open with. A document opens over its list, as if
    /// picked from it: the sidebar has the list selected, and Back returns
    /// to it.
    private static var initialScreens: (selection: Route?, path: [Route]) {
        let route = initialRoute
        if let route, case .document(let doctype, _) = route {
            return (.doctypeList(doctype), [route])
        }
        return (route, [])
    }

    /// Debug/automation hook: `TULA_ROUTE=list:<DocType>`,
    /// `TULA_ROUTE=doc:<DocType>:<Name>` or `TULA_ROUTE=report:<Name>` (via
    /// `SIMCTL_CHILD_TULA_ROUTE` on the simulator) opens a screen directly,
    /// as does `-ScreenshotRoute` in screenshot mode.
    private static var initialRoute: Route? {
        if let raw = ScreenshotMode.route ?? ProcessInfo.processInfo.environment["TULA_ROUTE"] {
            if raw.hasPrefix("report:") {
                // A financial statement by its name or its title, as the
                // sidebar selects it; any other report by its name.
                let name = String(raw.dropFirst("report:".count))
                if let descriptor = StandardReports.financialStatements.first(where: {
                    $0.name == name || $0.title == name
                }) {
                    return .report(descriptor)
                }
                return .queryReport(name: name, extra: [:])
            }
            if raw.hasPrefix("list:") {
                return .doctypeList(String(raw.dropFirst("list:".count)))
            }
            if raw.hasPrefix("doc:") {
                let parts = raw.dropFirst("doc:".count)
                    .split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    return .document(doctype: parts[0], name: parts[1])
                }
            }
            if raw == "reports" {
                return .reportBrowser
            }
            if raw.hasPrefix("tree:") {
                return .tree(String(raw.dropFirst("tree:".count)))
            }
            if raw.hasPrefix("workspace:") {
                return .workspace(String(raw.dropFirst("workspace:".count)))
            }
            if raw.hasPrefix("query:") {
                return .queryReport(name: String(raw.dropFirst("query:".count)), extra: [:])
            }
        }
        return .report(StandardReports.profitAndLoss)
    }
    /// Typed so the currently displayed route (`path.last ?? selection`)
    /// is readable for history recording.
    @State private var path: [Route] = RootView.initialScreens.path
    @State private var showingSettings = false
    @State private var showingOmnibar = false
    /// Chosen deliberately rather than left to the split view: the system
    /// default column layout wherever there's room (unchanged on macOS and
    /// iPad), and where it collapses to one stack (iPhone, the Duo's cover
    /// screen) the detail is on top, so launch opens the selected report —
    /// Profit and Loss — with the sidebar one Back away.
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .detail

    /// What the detail column is actually showing.
    private var currentRoute: Route? {
        path.last ?? selection
    }

    var body: some View {
        NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $preferredCompactColumn
        ) {
            SidebarView(selection: $selection, showingSettings: $showingSettings)
        } detail: {
            NavigationStack(path: $path) {
                Group {
                    if let selection {
                        RouteView(route: selection)
                    } else {
                        ContentUnavailableView(
                            "Select a Report", systemImage: "chart.bar.doc.horizontal")
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    RouteView(route: route)
                }
            }
        }
        .onChange(of: selection) {
            path = []
        }
        .onChange(of: currentRoute) { _, route in
            if let route { model.recordVisit(route) }
        }
        .onAppear {
            if let route = currentRoute { model.recordVisit(route) }
        }
        .onChange(of: model.pendingRoute) { _, route in
            if let route {
                selection = route
                preferredCompactColumn = .detail
                model.pendingRoute = nil
            }
        }
        .onChange(of: model.pendingPush) { _, route in
            if let route {
                path.append(route)
                model.pendingPush = nil
            }
        }
        .onChange(of: model.omnibarRequested) { _, requested in
            if requested {
                showingOmnibar = true
                model.omnibarRequested = false
            }
        }
        #if !os(macOS)
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
        #endif
        .sheet(isPresented: $showingOmnibar) {
            OmnibarView { route in
                showingOmnibar = false
                path.append(route)
                // ⌘K works from the sidebar too; collapsed, show the result.
                preferredCompactColumn = .detail
            }
        }
        .background(
            // Shortcuts without a menu item: ⌘K stays as the omnibar's
            // second spelling everywhere, and iOS hardware keyboards get
            // the rest — on macOS the Go menu owns those.
            Group {
                Button("") { showingOmnibar = true }
                    .keyboardShortcut("k", modifiers: .command)
                #if !os(macOS)
                    Button("") { showingOmnibar = true }
                        .keyboardShortcut("f", modifiers: .command)
                    Button("") { model.goBack() }
                        .keyboardShortcut("[", modifiers: .command)
                    Button("") { model.goForward() }
                        .keyboardShortcut("]", modifiers: .command)
                #endif
            }
            .hidden()
        )
        .onAppear {
            if ProcessInfo.processInfo.environment["TULA_OMNIBAR"] == "1" {
                showingOmnibar = true
            }
        }
        // Haptics, felt on iPhone. A tap as the user opens the write lock,
        // the firmer of the two, and one as they close it; then one for
        // each write they asked for, as it completes or fails.
        .sensoryFeedback(.impact(weight: .heavy), trigger: model.writeFeedback.unlocks)
        .sensoryFeedback(.impact(weight: .light), trigger: model.writeFeedback.locks)
        .sensoryFeedback(.success, trigger: model.writeFeedback.completions)
        .sensoryFeedback(.error, trigger: model.writeFeedback.failures)
        #if os(macOS)
            .modifier(HostWindowSize())
        #endif
    }
}

#if os(macOS)
    extension EnvironmentValues {
        /// The size of the window's content, for a sheet that scales with the
        /// window it is presented over: a sheet can only measure itself.
        @Entry var hostWindowSize: CGSize?
    }

    /// Publishes `hostWindowSize`. The size is this modifier's own state, so
    /// resizing the window re-evaluates only the views that read it.
    private struct HostWindowSize: ViewModifier {
        @State private var size: CGSize?

        func body(content: Content) -> some View {
            content
                .environment(\.hostWindowSize, size)
                .onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { newSize in
                    size = newSize
                }
        }
    }
#endif

/// The single Route → screen mapping. Three generic screens cover every
/// destination in the app (ARCHITECTURE.md §5).
struct RouteView: View {
    let route: Route

    var body: some View {
        // .id keeps per-screen @State (search text, quick filters, tab) from
        // leaking across sidebar selections, which reuse the same view slot.
        Group {
            switch route {
            case .report(let descriptor):
                ReportScreen(descriptor: descriptor)
            case .queryReport(let name, let extra):
                if let descriptor = StandardReports.financialStatements.first(where: {
                    $0.name == name
                }) {
                    ReportScreen(descriptor: descriptor, extra: extra)
                } else {
                    GenericReportScreen(reportName: name, extra: extra)
                }
            case .reportBrowser:
                ReportBrowserScreen()
            case .workspace(let name):
                WorkspaceScreen(workspaceName: name)
            case .doctypeList(let doctype):
                ListScreen(doctype: doctype)
            case .tree(let doctype, let filters):
                TreeScreen(doctype: doctype, company: filters["company"])
            case .linkedList(let doctype, let filters):
                ListScreen(doctype: doctype, initialFilters: filters)
            case .filteredList(let doctype, let conditions):
                ListScreen(
                    doctype: doctype,
                    initialConditions: conditions.compactMap(FilterCondition.init(listFilter:)))
            case .document(let doctype, let name):
                DocumentScreen(doctype: doctype, name: name)
            }
        }
        .id(route.stableID)
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: Route?
    @Binding var showingSettings: Bool

    var body: some View {
        List(selection: $selection) {
            Section("Financial Statements") {
                ForEach(StandardReports.financialStatements) { descriptor in
                    Label(descriptor.title, systemImage: descriptor.systemImage)
                        .tag(Route.report(descriptor))
                }
            }
            Section("Reports") {
                Label("All Reports", systemImage: "doc.text.magnifyingglass")
                    .tag(Route.reportBrowser)
            }
            if !model.workspaces.isEmpty {
                Section("Workspaces") {
                    ForEach(model.workspaces) { workspace in
                        Label(workspace.title, systemImage: workspaceSymbol(workspace.icon))
                            .tag(Route.workspace(workspace.name))
                    }
                }
            }
            Section("Browse") {
                ForEach(model.browseDoctypes, id: \.self) { doctype in
                    Label(doctype, systemImage: "doc.text")
                        .tag(doctype == "Account" ? Route.tree(doctype) : Route.doctypeList(doctype))
                }
            }
        }
        .navigationTitle("Tula")
        #if os(macOS)
            .safeAreaInset(edge: .bottom) {
                connectionFooter
            }
        #else
            // iOS: the footer's parts join the sidebar column's own bottom
            // toolbar, which follows the Duo's vertical bar where a custom
            // inset bar would not.
            .toolbar {
                ToolbarItem(placement: .status) {
                    connectionStatus
                }
                ToolbarItem(placement: .bottomBar) {
                    settingsButton
                }
            }
        #endif
    }

    /// Desk workspace icon names → SF Symbols.
    private func workspaceSymbol(_ icon: String?) -> String {
        switch icon {
        case "accounting": return "dollarsign.circle"
        case "buying": return "cart"
        case "sell", "selling": return "tag"
        case "stock": return "shippingbox"
        case "hr", "users": return "person.2"
        case "organization": return "building.2"
        case "manufacturing": return "gearshape.2"
        case "project", "projects": return "list.clipboard"
        case "crm": return "person.crop.circle.badge.checkmark"
        case "support": return "lifepreserver"
        case "asset", "assets": return "building.columns"
        case "quality": return "checkmark.seal"
        case "website": return "globe"
        case "tool", "tools": return "wrench.and.screwdriver"
        case "home": return "house"
        case "integration", "integrations": return "puzzlepiece.extension"
        case "setting", "settings": return "gearshape"
        case "file": return "folder"
        case "money-coins-1", "loan": return "banknote"
        default: return "square.grid.2x2"
        }
    }

    /// The macOS sidebar footer.
    private var connectionFooter: some View {
        HStack(spacing: 8) {
            connectionStatus
            Spacer()
            settingsButton
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
    }

    /// Demo (orange) / live (green) dot beside the data source's name; none
    /// in screenshots.
    private var connectionStatus: some View {
        HStack(spacing: 8) {
            if !ScreenshotMode.isOn {
                Circle()
                    .fill(model.isDemo ? Color.orange : Color.green)
                    .frame(width: 8, height: 8)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.dataSource.displayName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text("Read-only")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var settingsButton: some View {
        #if os(macOS)
            // The Mac's one Settings window, the same as Tula > Settings… (⌘,).
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Server settings")
        #else
            Button {
                showingSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Server settings")
        #endif
    }
}
