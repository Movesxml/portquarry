import SwiftUI
import UniformTypeIdentifiers

private struct GuestEntry: Identifiable {
    let directory: Bool
    let name: String
    let size: Int64
    let modified: Date
    var id: String { name }
}

private struct FileRequest: Identifiable {
    let title: String
    let destructive: Bool
    let run: () -> Void
    var id: String { title }
}

private struct GuestExport: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct ExportPicker: UIViewControllerRepresentable {
    let item: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [item], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

struct GuestFilesView: View {
    let identifier: String
    let backups: Bool
    @EnvironmentObject private var session: GuestSession
    @AppStorage("guestNetwork") private var network = false
    @AppStorage("sound") private var sound = true
    @State private var folder = ""
    @State private var rows = [GuestEntry]()
    @State private var name = ""
    @State private var clipboard: (String, String)?
    @State private var request: FileRequest?
    @State private var message: String?
    @State private var picking = false
    @State private var unzip = false
    @State private var export: GuestExport?
    @State private var temporary: URL?
    @State private var working = false

    private func child(_ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    var body: some View {
        List {
            if let message { Text(message).foregroundColor(.secondary) }
            if working { ProgressView() }
            if !backups && !folder.isEmpty {
                Section {
                    Button("Up One Folder") {
                        folder = folder.split(separator: "/").dropLast().joined(separator: "/")
                        refresh()
                    }
                    Button("Import File or Folder") { unzip = false; picking = true }
                    Button("Extract ZIP Here") { unzip = true; picking = true }
                    if let (operation, source) = clipboard {
                        Button("Paste \((source as NSString).lastPathComponent)") {
                            let target = child(name.isEmpty ? (source as NSString).lastPathComponent : name)
                            perform(operation, target, source)
                        }
                        Button("Cancel Paste") { clipboard = nil; name = "" }
                    }
                } header: { Text(folder).textCase(nil) }
            }
            if backups || !folder.isEmpty {
                Section {
                    TextField(backups ? "Backup name" : "Folder or paste name", text: $name)
                        .autocapitalization(.none).disableAutocorrection(true)
                    Button(backups ? "Create Backup" : "New Folder") {
                        perform(backups ? "backup" : "mkdir", backups ? name : child(name))
                    }.disabled(name.isEmpty || name.contains("/"))
                } footer: {
                    Text("Changes restart iOS 6. Existing names are never overwritten on import.")
                }
            }
            Section {
                if rows.isEmpty && !working { Text(backups ? "No backups" : "Empty folder").foregroundColor(.secondary) }
                ForEach(rows) { row in
                    HStack {
                        if backups {
                            Button {
                                request = FileRequest(title: "Replace current data with \(row.name)?", destructive: true) {
                                    perform("restore", row.name)
                                }
                            } label: {
                                VStack(alignment: .leading) {
                                    Label(row.name, systemImage: "clock.arrow.circlepath")
                                    Text(row.modified.formatted()).font(.caption).foregroundColor(.secondary)
                                }
                            }
                        } else if row.directory {
                            Button { folder = child(row.name); refresh() } label: {
                                Label(row.name, systemImage: "folder")
                            }.buttonStyle(.borderless)
                        } else {
                            Label(row.name, systemImage: "doc")
                        }
                        Spacer()
                        if backups || !row.directory {
                            Text(ByteCountFormatter.string(fromByteCount: row.size, countStyle: .file))
                                .font(.caption).foregroundColor(.secondary)
                        }
                        if !backups && !folder.isEmpty {
                            Menu {
                                if !row.directory { Button("Export") { save(row.name) } }
                                Button("Copy") { clipboard = ("copy", child(row.name)); name = "" }
                                Button("Move") { clipboard = ("move", child(row.name)); name = "" }
                                Button("Delete", role: .destructive) {
                                    request = FileRequest(title: "Delete \(row.name) and its contents?", destructive: true) {
                                        perform("delete", child(row.name))
                                    }
                                }
                            } label: { Image(systemName: "ellipsis.circle") }
                        }
                    }
                }
            }
        }
        .disabled(working)
        .navigationTitle(backups ? "Backups" : "App Files")
        .onAppear { refresh() }
        .fileImporter(isPresented: $picking, allowedContentTypes: unzip ? [.zip] : [.item, .folder]) { result in
            do {
                let url = try result.get()
                let dest = unzip ? folder : child(url.lastPathComponent)
                request = FileRequest(title: "Import \(url.lastPathComponent) into \(folder)?", destructive: false) {
                    let access = url.startAccessingSecurityScopedResource()
                    perform(unzip ? "unzip" : "import", dest, url.path) {
                        if access { url.stopAccessingSecurityScopedResource() }
                    }
                }
            } catch { message = error.localizedDescription }
        }
        .alert(request?.title ?? "", isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
               presenting: request) { item in
            Button("Cancel", role: .cancel) {}
            Button("Continue", role: item.destructive ? .destructive : nil, action: item.run)
        }
        .sheet(item: $export, onDismiss: cleanUp) { item in ExportPicker(item: item.url) }
    }

    private func cleanUp() {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
    }

    private func save(_ name: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            temporary = dir
            perform("export", child(name), dir.appendingPathComponent(name).path)
        } catch { message = error.localizedDescription }
    }

    private func refresh() { perform(backups ? "backups" : "list", folder) }

    private func perform(_ op: String, _ path: String, _ other: String = "", done: @escaping () -> Void = {}) {
        working = true
        message = nil
        let volume = session.rustDataDirectory.path
        let storage = session.documents.path
        let listing = op == "list" || op == "backups"
        session.fileOperation(writing: !listing && op != "export", network: network, sound: sound, work: {
            var bytes = Data()
            var error = [CChar](repeating: 0, count: 1024)
            let ok = withUnsafeMutablePointer(to: &bytes) { pointer in
                pq_app_files(op, volume, storage, identifier, path, other, { context, data, count in
                    guard let context, let data else { return }
                    context.assumingMemoryBound(to: Data.self).pointee = Data(bytes: data, count: count)
                }, pointer, &error, error.count)
            }
            guard ok else { throw AppDataError(String(cString: error)) }
            return try PropertyListDecoder().decode([String].self, from: bytes)
        }) { result in
            done()
            working = false
            do {
                let fields = try result.get()
                if listing {
                    rows = stride(from: 0, to: fields.count, by: 4).map { i in
                        GuestEntry(directory: fields[i] == "d", name: fields[i+1], size: Int64(fields[i+2]) ?? 0,
                                   modified: Date(timeIntervalSince1970: Double(fields[i+3]) ?? 0))
                    }
                } else if op == "export" {
                    export = GuestExport(url: URL(fileURLWithPath: other))
                } else {
                    name = ""
                    clipboard = nil
                    refresh()
                }
            } catch {
                if listing { rows = [] }
                if op == "export" { cleanUp() }
                message = error.localizedDescription
            }
        }
    }
}
