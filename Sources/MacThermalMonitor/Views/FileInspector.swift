import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import MTMCore

struct InspectedFile: Identifiable {
    var id: String { path }
    let path: String
    var scanned: UInt64? = nil
    var url: URL { URL(fileURLWithPath: path) }
    var owner: String? {
        guard let part = url.pathComponents.first(where: { $0.lowercased().hasSuffix(".app") }) else { return nil }
        return String(part.dropLast(4))
    }
    var explanation: String? {
        if path == "/private/var/vm/sleepimage" { return L("macOS manages this sleep image to preserve memory during sleep.") }
        if url.pathExtension.lowercased() == "pak" {
            if let owner { return L("Resource package inside %@. Removing it may prevent the app from working.", owner) }
            return L("Package of resources, often used by games. Its contents depend on the application.")
        }
        if let owner { return L("Part of the %@ application bundle. Keep its contents together.",owner) }
        if path.hasPrefix("/System/") { return L("This file is managed by macOS. It is protected here.") }
        if url.pathExtension.lowercased() == "plist" { return L("Property list used for settings or configuration.") }
        return nil
    }
}

struct FileInspector: View {
    let file: InspectedFile
    @Environment(\.dismiss) private var dismiss
    @State private var preview: URL?
    private struct Metadata: Sendable {
        let localizedTypeDescription: String?
        let fileSize: Int?
        let contentModificationDate: Date?
        let isRegularFile: Bool?
        let isReadable: Bool?
    }
    @State private var info: Metadata?
    @State private var failure: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 48,height: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(file.url.lastPathComponent).font(.title3.bold()).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    Text(info?.localizedTypeDescription ?? file.url.pathExtension.uppercased()).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if let text = file.explanation {
                Label(text, systemImage: "info.circle").fixedSize(horizontal: false,vertical: true)
                    .padding(12).frame(maxWidth: .infinity,alignment: .leading).background(Color.accentColor.opacity(0.1),in: RoundedRectangle(cornerRadius: 10))
            }
            if let failure { Text(failure).foregroundStyle(.orange).textSelection(.enabled) }
            else if info == nil { ProgressView().controlSize(.small) }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                if let owner = file.owner { field(L("Application"),owner) }
                if let bytes = file.scanned { field(L("On disk at last scan"),Fmt.bytes(bytes)) }
                if let info, info.isRegularFile == true, let size = info.fileSize { field(L("Logical size"),Fmt.bytes(UInt64(max(size,0)))) }
                if let date = info?.contentModificationDate { field(L("Modified"),date.formatted()) }
                field(L("Location"),file.path)
            }
            Divider()
            HStack {
                Button { copyToPasteboard(file.path); copied = true } label: { Label(copied ? L("Copied") : L("Copy path"),systemImage: copied ? "checkmark" : "doc.on.doc") }
                Spacer()
                Button(L("Reveal in Finder")) { revealInFinder(file.path) }.disabled(info == nil)
                Button { preview = file.url } label: { Label(L("Quick Look"),systemImage:"eye") }
                    .keyboardShortcut(.space,modifiers: []).buttonStyle(.borderedProminent)
                    .disabled(info?.isRegularFile != true || info?.isReadable != true)
            }
        }
        .padding(22).frame(width: 580)
        .quickLookPreview($preview)
        .task(id:file.path) {
            let url = file.url
            do {
                let values = try await Task.detached(priority: .userInitiated) {
                    let v = try url.resourceValues(forKeys: [.localizedTypeDescriptionKey,.fileSizeKey,.contentModificationDateKey,.isRegularFileKey,.isReadableKey])
                    return Metadata(localizedTypeDescription:v.localizedTypeDescription,fileSize:v.fileSize,contentModificationDate:v.contentModificationDate,isRegularFile:v.isRegularFile,isReadable:v.isReadable)
                }.value
                info = values
            } catch { failure = error.localizedDescription }
        }
    }
    private func field(_ name: String,_ value: String) -> some View {
        GridRow(alignment:.top) {
            Text(name).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineLimit(5).truncationMode(.middle).help(value)
        }
    }
}

// A folder from an older scan may have become a package, link or executable.
func revealFolderContents(_ path: String) {
    let url = URL(fileURLWithPath:path)
    guard let values = try? url.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey,.isSymbolicLinkKey]),
          values.isDirectory == true, values.isPackage == false, values.isSymbolicLink == false else {
        revealInFinder(path); return
    }
    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath:path)
}
