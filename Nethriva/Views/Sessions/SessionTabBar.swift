import SwiftUI

struct SessionTabBar: View {
    static let rowHeight: CGFloat = 30

    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var recovery: SessionRecovery
    @EnvironmentObject private var surfaces: SessionSurfaceStore

    let position: SessionTabPosition
    let sidebarVisible: Bool
    let showSidebar: () -> Void
    let isFullScreen: Bool
    let canEnterFullScreen: Bool
    let toggleFullScreen: () -> Void
    let checkForUpdates: () -> Void

    private var axis: Axis.Set { position.isVertical ? .vertical : .horizontal }
    private var stack: AnyLayout {
        position.isVertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    }

    var body: some View {
        stack {
            if isFullScreen && !sidebarVisible {
                control("Show Sidebar", icon: "sidebar.left", action: showSidebar)
                separator
            }
            ScrollViewReader { reader in
                ScrollView(axis, showsIndicators: false) {
                    stack {
                        ForEach(appState.tabs) { tab in
                            tabItem(tab)
                                .id(tab.id)
                        }
                    }
                }
                .onChange(of: appState.selectedTabID, initial: true) { _, id in
                    if let id { reader.scrollTo(id) }
                }
                .onChange(of: position) {
                    if let id = appState.selectedTabID { reader.scrollTo(id) }
                }
            }
            separator
            optionsMenu
            separator
            control(isFullScreen ? "Exit Full Screen" : "Enter Full Screen",
                    icon: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    action: toggleFullScreen)
                .disabled(!isFullScreen && !canEnterFullScreen)
        }
        .background(.bar)
        .overlay(alignment: dividerAlignment) { separatorLine }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session tab bar")
    }

    private var optionsMenu: some View {
        Menu {
            if recovery.suspended {
                Label("Network interrupted. Retry transfers after reconnecting.", systemImage: "network.slash")
                Divider()
            }
            if let id = appState.selectedTabID, !appState.layout.detached.contains(id),
               let lifetime = surfaces.entries[id]?.lifetime {
                WorkspaceRDPOptions(lifetime: lifetime)
            }
            Button {
                openWindow(id: "connection-editor", value: ConnectionEditorRequest())
            } label: { Label("New Connection…", systemImage: "plus") }
            Button {
                openWindow(id: "credential-manager")
            } label: { Label("Credential Profiles…", systemImage: "key.horizontal") }
            Button {
                appState.chooseConnectionArchiveToImport()
            } label: { Label("Import Connections…", systemImage: "square.and.arrow.down") }
            Button {
                appState.requestConnectionExport()
            } label: { Label("Export Connections…", systemImage: "square.and.arrow.up") }
            Divider()
            SettingsLink { Label("Settings…", systemImage: "gearshape") }
            Button(action: checkForUpdates) { Label("Check for Updates…", systemImage: "arrow.down.circle") }
            Button {
                openWindow(id: NethrivaWindow.help)
            } label: { Label("Nethriva Help", systemImage: "questionmark.circle") }
        } label: {
            controlLabel("Options", icon: recovery.suspended ? "exclamationmark.circle" : "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("Options")
        .help(recovery.suspended ? "Options · Network interrupted" : "Session and app options")
    }

    private var separator: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: position.isVertical ? nil : 1, height: position.isVertical ? 1 : 18)
            .allowsHitTesting(false)
    }

    private var separatorLine: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: position.isVertical ? 1 : nil, height: position.isVertical ? nil : 1)
            .allowsHitTesting(false)
    }

    private var dividerAlignment: Alignment {
        switch position {
        case .top: .bottom
        case .bottom: .top
        case .left: .trailing
        case .right: .leading
        }
    }

    private func control(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            controlLabel(title, icon: icon)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    private func controlLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            if position.isVertical { Text(title) }
        }
        .frame(maxWidth: position.isVertical ? .infinity : nil, alignment: .leading)
        .frame(height: Self.rowHeight)
        .padding(.horizontal, 9)
        .contentShape(Rectangle())
    }

    private func tabItem(_ tab: SessionTab) -> some View {
        let selected = appState.selectedTabID == tab.id
        return HStack(spacing: 0) {
            Button {
                surfaces.activate(tab.id)
            } label: {
                Label(tab.title, systemImage: tab.systemImage)
                    .lineLimit(1)
                    .frame(maxWidth: position.isVertical ? .infinity : nil, alignment: .leading)
                    .frame(height: Self.rowHeight)
                    .padding(.leading, 9)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(tab.title) session tab")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .help(tab.title)

            Button {
                appState.close(tabID: tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .frame(width: 26, height: Self.rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close session")
            .accessibilityLabel("Close \(tab.title) session")
        }
        .background(selected ? Color.accentColor.opacity(0.16) : .clear)
        .contextMenu {
            Button("Detach to Window") { surfaces.detach(tab.id) }
            Button("Return to Workspace") { surfaces.dock(tab.id) }.disabled(!appState.layout.detached.contains(tab.id))
            Button("Show beside current session") {
                appState.layout.showSplit(with: tab.id, tabs: appState.tabs, direction: .horizontal)
                appState.selectedTabID = tab.id
            }.disabled(!appState.layout.canSplit(tab.id, tabs: appState.tabs))
            Button("Stack below current session") {
                appState.layout.showSplit(with: tab.id, tabs: appState.tabs, direction: .vertical)
                appState.selectedTabID = tab.id
            }.disabled(!appState.layout.canSplit(tab.id, tabs: appState.tabs))
            if tab.connection.kind == .ssh, tab.tool == .primary,
               appState.layout.isSSHSplit(tabs: appState.tabs), !appState.layout.panes.contains(tab.id) {
                Button("Add to SSH Split") {
                    appState.layout.addSSH(tab.id, tabs: appState.tabs)
                    appState.selectedTabID = tab.id
                }.disabled(!appState.layout.canAddSSH(tab.id, tabs: appState.tabs))
            }
            if appState.layout.panes.contains(tab.id) {
                Button("Equal Pane Sizes") { appState.layout.equalize() }
                Button("Remove from Split") {
                    appState.layout.removePane(tab.id)
                    appState.selectedTabID = tab.id
                }
            }
            Button("Single Pane") {
                appState.layout.showSingle(tab.id)
                appState.selectedTabID = tab.id
            }
            Divider()
            Button("Close Session", role: .destructive) { appState.close(tabID: tab.id) }
        }
    }
}

private struct WorkspaceRDPOptions: View {
    @ObservedObject var lifetime: SessionLifetime

    var body: some View {
        if let options = lifetime.rdpOptions {
            options
            Divider()
        }
    }
}
