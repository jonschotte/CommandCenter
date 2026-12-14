import SwiftUI
import AppKit

/// Where projects live. Folder pickers open here, and new sessions fall back to it.
let codeProjectsRoot = (NSHomeDirectory() as NSString).appendingPathComponent("Documents/Code Projects")

/// Small popover for starting Claude in a chosen folder. Opens on Code Projects; click a folder to
/// start there, or its arrow to look inside it and pick a subfolder.
struct ClaudeFolderPicker: View {
    @EnvironmentObject var store: SessionStore
    @Binding var isPresented: Bool
    @State private var current = codeProjectsRoot
    @State private var filter = ""
    @State private var skipPermissions = false

    private static func subfolders(of dir: String) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        return names.filter { !$0.hasPrefix(".") }
            .map { (dir as NSString).appendingPathComponent($0) }
            .filter { var isDir: ObjCBool = false; return fm.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue }
            .filter { !($0 as NSString).lastPathComponent.hasSuffix(".app") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func matches(_ path: String) -> Bool {
        filter.isEmpty || (path as NSString).lastPathComponent.localizedCaseInsensitiveContains(filter)
    }

    private var atRoot: Bool { current == codeProjectsRoot }

    var body: some View {
        let folders = Self.subfolders(of: current).filter(matches)
        // Recent folders outside Code Projects, shown only on the top level.
        let recents = atRoot ? store.recentDirectories.filter {
            !$0.hasPrefix(codeProjectsRoot + "/") && FileManager.default.fileExists(atPath: $0) && matches($0)
        } : []
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if !atRoot {
                    Button { go((current as NSString).deletingLastPathComponent) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.borderless).help("Back")
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text((current as NSString).lastPathComponent).font(.headline).lineLimit(1)
                    Text((current as NSString).abbreviatingWithTildeInPath).font(.caption2)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer()
                if !atRoot {
                    Button("Start Here") { start(current) }.buttonStyle(.borderedProminent)
                        .help("Start Claude in this folder")
                }
            }
            TextField("Filter", text: $filter)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let first = folders.first ?? recents.first { start(first) } }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(folders, id: \.self) { row($0) }
                    if folders.isEmpty {
                        Text(filter.isEmpty ? "No subfolders" : "No matching folders")
                            .foregroundStyle(.secondary).padding(.vertical, 6)
                    }
                    if !recents.isEmpty {
                        Text("Recent elsewhere").font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                        ForEach(recents, id: \.self) { row($0, showPath: true) }
                    }
                }
            }
            .frame(height: 260)
            Divider()
            HStack {
                Toggle("Skip permissions", isOn: $skipPermissions)
                    .toggleStyle(.checkbox)
                    .help("Start with --dangerously-skip-permissions: it runs commands and edits files without asking")
                Spacer()
                Button("Browse…") {
                    isPresented = false
                    let skip = skipPermissions, from = current
                    DispatchQueue.main.async {
                        if let d = pickFolder(startingAt: from) { store.newClaude(skipPermissions: skip, in: d) }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 340)
    }

    @ViewBuilder private func row(_ d: String, showPath: Bool = false) -> some View {
        let hasChildren = !Self.subfolders(of: d).isEmpty
        HStack(spacing: 0) {
            Button { start(d) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder").foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 0) {
                        Text((d as NSString).lastPathComponent).lineLimit(1)
                        if showPath {
                            Text((d as NSString).abbreviatingWithTildeInPath).font(.caption2)
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .padding(.vertical, 3).padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
            .help("Start Claude in \((d as NSString).abbreviatingWithTildeInPath)")
            if hasChildren {
                Button { go(d) } label: {
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        .frame(width: 28, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show subfolders")
            }
        }
    }

    private func go(_ dir: String) {
        current = dir
        filter = ""
    }

    private func start(_ dir: String) {
        isPresented = false
        store.newClaude(skipPermissions: skipPermissions, in: dir)
    }
}
