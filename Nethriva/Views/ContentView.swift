import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var appState: AppState
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var columnsBeforeFullScreen: NavigationSplitViewVisibility?
    @State private var isFullScreen = false
    @State private var windowProbe = NSView()

    let checkForUpdates: () -> Void

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            ConnectionSidebarView(
                onNewConnection: { group in
                    openWindow(
                        id: "connection-editor",
                        value: ConnectionEditorRequest(initialGroup: group)
                    )
                },
                onEditConnection: { connection in
                    openWindow(
                        id: "connection-editor",
                        value: ConnectionEditorRequest(connection: connection)
                    )
                },
                onHideSidebar: isFullScreen ? { columns = .detailOnly } : nil
            )
                .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 360)
        } detail: {
            SessionWorkspaceView(
                sidebarVisible: columns != .detailOnly,
                showSidebar: { columns = .all },
                isFullScreen: isFullScreen,
                toggleFullScreen: { windowProbe.window?.toggleFullScreen(nil) },
                checkForUpdates: checkForUpdates
            )
        }
        .toolbar(isFullScreen ? .hidden : .automatic, for: .windowToolbar)
        .background {
            WorkspaceWindowReader(view: windowProbe, updateFullScreen: updateFullScreen)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { notification in
            if notification.object as? NSWindow === windowProbe.window { updateFullScreen(true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
            if notification.object as? NSWindow === windowProbe.window { updateFullScreen(false) }
        }
        .onChange(of: appState.connectionSearchFocusRequest) { columns = .all }
        .alert("Nethriva Data Notice", isPresented: Binding(
            get: { appState.persistenceNotice != nil },
            set: { if !$0 { appState.persistenceNotice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(appState.persistenceNotice ?? "")
        }
        .onChange(of: appState.connectionTransferRequest?.id) { _, _ in
            guard let request = appState.connectionTransferRequest else { return }
            openWindow(id: "connection-transfer", value: request)
            appState.connectionTransferRequest = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            appState.shutdownSSHTransports()
        }
    }

    private func updateFullScreen(_ active: Bool) {
        guard active != isFullScreen else { return }
        isFullScreen = active
        if active {
            columnsBeforeFullScreen = columns
            columns = .detailOnly
        } else if let columnsBeforeFullScreen {
            columns = columnsBeforeFullScreen
            self.columnsBeforeFullScreen = nil
        }
    }
}

private struct WorkspaceWindowReader: NSViewRepresentable {
    let view: NSView
    let updateFullScreen: (Bool) -> Void

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window { updateFullScreen(window.styleMask.contains(.fullScreen)) }
        }
    }
}

struct ConnectionEditorRequest: Codable, Hashable, Identifiable {
    let id: UUID
    let connectionID: UUID?
    let initialGroup: String?

    init(connection: RemoteConnection? = nil, initialGroup: String? = nil) {
        self.id = connection?.id ?? UUID()
        self.connectionID = connection?.id
        self.initialGroup = initialGroup
    }
}
