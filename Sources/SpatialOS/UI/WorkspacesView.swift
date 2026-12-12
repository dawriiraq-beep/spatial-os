import SwiftUI

/// Spatial Workspaces: save the current window arrangement (plus world and immersion) under a name, bring any
/// saved one back with a single tap, rename or delete them.
struct WorkspacesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var renaming: SpatialWorkspace?
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        TextField("Name (e.g. Movie night)", text: $newName)
                            .textInputAutocapitalization(.words)
                            .submitLabel(.done)
                            .onSubmit(saveCurrent)
                        Button("Save", action: saveCurrent)
                            .buttonStyle(.borderedProminent)
                            .disabled(model.windows.windows.isEmpty)
                    }
                } header: {
                    Text("Save current layout")
                } footer: {
                    Text("Saves every open app window around you, plus the current world and immersion. Restoring places them around wherever you are.")
                }

                Section("Saved workspaces") {
                    if model.workspaces.isEmpty {
                        Text("No workspaces yet")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.workspaces) { workspace in
                        Button {
                            model.restoreWorkspace(workspace)
                            dismiss()
                        } label: {
                            WorkspaceRow(workspace: workspace)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { model.deleteWorkspace(workspace) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                renameText = workspace.name
                                renaming = workspace
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            .tint(.indigo)
                        }
                    }
                }
            }
            .navigationTitle("Workspaces")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Rename workspace", isPresented: Binding(get: { renaming != nil },
                                                            set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renameText)
                Button("Rename") {
                    if let workspace = renaming { model.renameWorkspace(workspace, to: renameText) }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func saveCurrent() {
        model.saveWorkspace(named: newName)
        newName = ""
    }
}

private struct WorkspaceRow: View {
    let workspace: SpatialWorkspace

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 20, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .frame(width: 44, height: 44)
                .background(Circle().fill(LinearGradient(colors: [.cyan.opacity(0.45), .white.opacity(0.06)],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 3) {
                Text(workspace.name).font(.body.weight(.semibold)).lineLimit(1)
                Text(workspace.summary).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.uturn.forward.circle.fill")
                .font(.title3)
                .foregroundStyle(.cyan)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}
