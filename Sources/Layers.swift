import SwiftUI

/// A notebook's layers: tap one to write on it, show or hide it, lock it, fade it, rename it,
/// drag to change the order, add or delete layers, and hide the paper underneath.
struct LayersPanel: View {
    @EnvironmentObject var store: LibraryStore
    let notebookId: UUID
    var isCanvas = false
    /// Takes the layer's writing and objects off every page (before it's removed from the list).
    var onDeleteLayer: (UInt8) -> Void = { _ in }
    var onDone: () -> Void = {}

    @State private var renaming: NoteLayer?
    @State private var renameText = ""
    @State private var deleting: NoteLayer?

    private var notebook: Notebook? { store.notebook(notebookId) }
    /// Top layer first, as they stack on the page.
    private var topFirst: [NoteLayer] { (notebook?.layerList ?? []).reversed() }
    private var activeId: UInt8 { notebook?.currentLayer.id ?? 0 }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(topFirst) { l in
                        row(l)
                    }
                    .onMove(perform: move)
                } footer: {
                    Text("Tap a layer to write on it. New writing, text, photos and stickies go on that layer, and the eraser and lasso only touch it. Hidden layers are left out of pictures and PDFs.")
                }

                Section {
                    Button {
                        addLayer()
                    } label: {
                        Label("Add Layer", systemImage: "plus.square.on.square")
                    }
                    .disabled(topFirst.count >= 20)
                }

                if !isCanvas {
                    Section {
                        Toggle(isOn: Binding(get: { !(notebook?.backgroundHidden ?? false) },
                                             set: { on in update { $0.backgroundHidden = on ? nil : true } })) {
                            Label("Show Paper", systemImage: "doc.plaintext")
                        }
                    } footer: {
                        Text("Turn off to hide the lines, PDF or picture under the writing and see only your notes.")
                    }
                }
            }
            .navigationTitle("Layers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onDone).fontWeight(.semibold)
                }
            }
            .alert("Rename Layer", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renameText)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Rename") {
                    if let l = renaming {
                        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty { change(l.id) { $0.name = name } }
                    }
                    renaming = nil
                }
            }
            .alert(deleting.map { "Delete “\($0.name)”?" } ?? "", isPresented: Binding(get: { deleting != nil },
                                                                                        set: { if !$0 { deleting = nil } })) {
                Button("Cancel", role: .cancel) { deleting = nil }
                Button("Delete", role: .destructive) {
                    if let l = deleting { delete(l) }
                    deleting = nil
                }
            } message: {
                Text("Its writing, text, photos and stickies on every page are deleted too. This can't be undone.")
            }
        }
    }

    private func row(_ l: NoteLayer) -> some View {
        let active = l.id == activeId
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: active ? "pencil.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(active ? Theme.action : Color.secondary.opacity(0.5))
                VStack(alignment: .leading, spacing: 1) {
                    Text(l.name)
                        .font(.body.weight(active ? .semibold : .regular))
                        .foregroundStyle(l.visible ? Color.primary : Color.secondary)
                    if active || l.opacity < 0.999 || l.locked || !l.visible {
                        Text(caption(l, active: active))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    change(l.id) { $0.locked.toggle() }
                } label: {
                    Image(systemName: l.locked ? "lock.fill" : "lock.open")
                        .font(.system(size: 17))
                        .foregroundStyle(l.locked ? Color.orange : Color.secondary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(l.locked ? "Unlock" : "Lock")
                Button {
                    change(l.id) { $0.visible.toggle() }
                } label: {
                    Image(systemName: l.visible ? "eye" : "eye.slash")
                        .font(.system(size: 17))
                        .foregroundStyle(l.visible ? Theme.action : Color.secondary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(l.visible ? "Hide" : "Show")
            }
            if active {
                HStack(spacing: 10) {
                    Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { l.opacity }, set: { v in change(l.id) { $0.opacity = v } }),
                           in: 0.1...1)
                    Text("\(Int((l.opacity * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
                .padding(.leading, 32)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { update { $0.activeLayer = l.id == 0 && $0.layers == nil ? nil : l.id } }
        .contextMenu {
            Button { renameText = l.name; renaming = l } label: { Label("Rename", systemImage: "pencil") }
            if topFirst.count > 1 {
                Button(role: .destructive) { deleting = l } label: { Label("Delete Layer", systemImage: "trash") }
            }
        }
        .swipeActions(edge: .trailing) {
            if topFirst.count > 1 {
                Button(role: .destructive) { deleting = l } label: { Label("Delete", systemImage: "trash") }
            }
            Button { renameText = l.name; renaming = l } label: { Label("Rename", systemImage: "pencil") }
                .tint(.gray)
        }
    }

    private func caption(_ l: NoteLayer, active: Bool) -> String {
        var parts: [String] = []
        if active { parts.append(l.locked || !l.visible ? "Selected (can't write: \(l.locked ? "locked" : "hidden"))" : "Writing here") }
        if !l.visible { parts.append("Hidden") }
        if l.locked { parts.append("Locked") }
        if l.opacity < 0.999 { parts.append("\(Int((l.opacity * 100).rounded()))%") }
        return parts.joined(separator: " · ")
    }

    // MARK: Changes

    private func update(_ change: (inout Notebook) -> Void) {
        guard var n = store.notebook(notebookId) else { return }
        change(&n)
        store.updateNotebook(n)
    }

    private func change(_ id: UInt8, _ edit: (inout NoteLayer) -> Void) {
        update { n in
            var list = n.layerList
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            edit(&list[i])
            n.layerList = list
        }
    }

    private func addLayer() {
        update { n in
            var list = n.layerList
            let used = Set(list.map(\.id))
            guard let id = (UInt8(0)...UInt8(254)).first(where: { !used.contains($0) }) else { return }
            var number = list.count + 1
            while list.contains(where: { $0.name == "Layer \(number)" }) { number += 1 }
            list.append(NoteLayer(id: id, name: "Layer \(number)"))
            n.layers = list
            n.activeLayer = id
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func move(from source: IndexSet, to destination: Int) {
        update { n in
            var top = Array(n.layerList.reversed())
            top.move(fromOffsets: source, toOffset: destination)
            n.layers = top.reversed()
        }
    }

    private func delete(_ l: NoteLayer) {
        guard topFirst.count > 1 else { return }
        onDeleteLayer(l.id)
        update { n in
            var list = n.layerList
            list.removeAll { $0.id == l.id }
            n.layerList = list
            if n.activeLayer == l.id || n.activeLayer == nil {
                n.activeLayer = list.last?.id
            }
            if n.layers == nil { n.activeLayer = nil }
        }
    }
}

/// The small chip that says which layer you're writing on (shown once a notebook has layers).
struct LayerChip: View {
    let layer: NoteLayer
    var paperHidden = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: layer.locked ? "lock.fill" : (layer.visible ? "square.3.layers.3d" : "eye.slash"))
                Text(layer.name).lineLimit(1)
                if paperHidden { Image(systemName: "doc.plaintext").opacity(0.6) }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(layer.locked || !layer.visible ? Color.orange : Theme.action)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().stroke(Color.primary.opacity(0.08)))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Layers: writing on \(layer.name)")
    }
}
