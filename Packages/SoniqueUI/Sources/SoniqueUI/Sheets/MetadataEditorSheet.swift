import SoniqueCore
import SoniqueIO
import SwiftUI
import UniformTypeIdentifiers

/// Saved metadata templates (Metadata Editor ▸ Template).
@MainActor
enum MetadataTemplates {
    private static let key = "SoniqueMetadataTemplates"
    private static let defaultKey = "SoniqueMetadataDefaultTemplate"

    static var all: [String: ProjectMetadata] {
        get { (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode([String: ProjectMetadata].self, from: $0) } ?? [:] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static var defaultTemplate: ProjectMetadata? {
        get { UserDefaults.standard.data(forKey: defaultKey).flatMap { try? JSONDecoder().decode(ProjectMetadata.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: defaultKey) }
    }
}

/// File ▸ Metadata Editor: standard tags, artwork, custom tags and templates. Opened from Export it
/// sits on top of the export sheet and returns to it.
struct MetadataEditorSheet: View {
    @Bindable var model: DocumentModel
    @State private var m = ProjectMetadata()
    @State private var customKey = ""
    @State private var customValue = ""
    @State private var templateName = ""
    @State private var askTemplate = false
    @State private var confirmClear = false
    @State private var dropTargeted = false
    @State private var artworkError: String?
    @State private var usesDefault = MetadataTemplates.defaultTemplate != nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // "File Details" everywhere a person sees it, and Apply rather than Save (S-12, S-16, S-31).
        NoirSheet("File Details", systemImage: "tag", width: .large, primaryTitle: "Apply", primary: {
            let value = m
            model.edit("Edit File Details") { p, _ in p.metadata = value }
            dismiss()
        }, secondary: {
            templatesMenu
            Button("Clear All") { confirmClear = true }.buttonStyle(.noirLarge).disabled(m.isEmpty)
        }) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 18) { artwork; fields }
                VStack(alignment: .leading, spacing: 18) { artwork; fields }
            }
        }
        .onAppear { m = model.project.metadata.isEmpty ? (MetadataTemplates.defaultTemplate ?? model.project.metadata) : model.project.metadata }
        .alert("Save Template", isPresented: $askTemplate) {
            TextField("Template name", text: $templateName)
            Button("Save") {
                let n = templateName.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { MetadataTemplates.all[n] = m }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Clear every field?", isPresented: $confirmClear) {
            Button("Clear All", role: .destructive) { m = ProjectMetadata() }
        } message: {
            Text("Nothing changes until you choose Apply.")
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 18) {
            NoirSection("Tags") {
                field("Title", $m.title)
                field("Artist", $m.artist)
                field("Album", $m.album)
                field("Album artist", $m.albumArtist)
                field("Composer", $m.composer)
                field("Track", $m.trackNumber)
                field("Year", $m.year)
                NoirPicker("Genre", selection: $m.genre) {
                    Text("None").tag("")
                    if !m.genre.isEmpty && !MetadataIO.standardGenres.contains(m.genre) { Text(m.genre).tag(m.genre) }
                    ForEach(MetadataIO.standardGenres, id: \.self) { Text($0).tag($0) }
                }
                field("Copyright", $m.copyright)
            }
            NoirSection("Comments") {
                NoirTextArea("Comments", text: $m.comments, minHeight: 60).padding(.vertical, 4)
            }
            NoirSection("Custom Tags") {
                ForEach(m.custom.keys.sorted(), id: \.self) { k in
                    NoirRow(verbatim: k) {
                        HStack(spacing: 6) {
                            TextField(k, text: Binding(get: { m.custom[k] ?? "" }, set: { m.custom[k] = $0 })).frame(maxWidth: 200)
                            Button { m.custom[k] = nil } label: { Image(systemName: "minus") }
                                .buttonStyle(NoirIconKeyStyle(size: 24))
                                .help("Remove the tag “\(k)”")
                                .accessibilityLabel("Remove the tag \(k)")
                        }
                    }
                }
                NoirRow("New tag") {
                    HStack(spacing: 6) {
                        TextField("Name", text: $customKey).frame(width: 100)
                        // Return in the value field adds the tag (S-09).
                        TextField("Value", text: $customValue).frame(maxWidth: 140).onSubmit { addTag() }
                        Button("Add") { addTag() }
                        .buttonStyle(.noirCompact)
                        .disabled(customKey.trimmingCharacters(in: .whitespaces).isEmpty)
                        .help(customKey.trimmingCharacters(in: .whitespaces).isEmpty ? "Name the tag first" : "Add the tag")
                    }
                }
            }
        }
        .frame(minWidth: 380)
    }

    private func addTag() {
        let k = customKey.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return }
        m.custom[k] = customValue
        customKey = ""
        customValue = ""
    }

    private func setArtwork(_ d: Data?) {
        if let d, NSImage(data: d) != nil {
            m.artwork = d
            artworkError = nil
        } else {
            artworkError = "That image couldn't be read. Choose a PNG, JPEG or HEIC file."
        }
    }

    private func field(_ label: LocalizedStringKey, _ text: Binding<String>) -> some View {
        NoirRow(label) { TextField(label, text: text).frame(maxWidth: 240) }
    }

    private var artwork: some View {
        let shape = RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous)
        return VStack(spacing: 8) {
            Group {
                if let d = m.artwork, let img = NSImage(data: d) {
                    Image(nsImage: img).resizable().scaledToFill()
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo").font(.system(size: 30, weight: .light))
                        Text("Drop artwork here").font(Noir.detailFont)
                    }
                    .foregroundStyle(Noir.ink2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: 160, height: 160)
            .clipShape(shape)
            .background(shape.fill(Noir.tray))
            .overlay(shape.strokeBorder(dropTargeted ? Noir.ink : Noir.hairline, style: StrokeStyle(lineWidth: 1, dash: m.artwork == nil ? [4, 3] : [])))
            .dropDestination(for: URL.self) { urls, _ in
                guard let u = urls.first else { return false }
                setArtwork(try? Data(contentsOf: u))
                return artworkError == nil
            } isTargeted: { dropTargeted = $0 }
            .accessibilityLabel(m.artwork == nil ? "No artwork" : "Artwork")
            HStack(spacing: 6) {
                Button("Choose") {
                    let p = NSOpenPanel()
                    p.allowedContentTypes = [.png, .jpeg, .heic]
                    if p.runModal() == .OK, let u = p.url { setArtwork(try? Data(contentsOf: u)) }
                }
                .buttonStyle(.noirCompact)
                Button("Remove") { m.artwork = nil }.buttonStyle(.noirCompact).disabled(m.artwork == nil)
            }
            if let artworkError {
                Text(artworkError).font(Noir.detailFont).foregroundStyle(Noir.warn).frame(width: 160).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var templatesMenu: some View {
        Menu {
            let all = MetadataTemplates.all
            ForEach(all.keys.sorted(), id: \.self) { k in Button("Use “\(k)”") { if let t = all[k] { m = t } } }
            if !all.isEmpty { NoirMenuSeparator() }
            Button("Save as Template…") { templateName = ""; askTemplate = true }
            NoirMenuSeparator()
            // A check mark shows when new projects start with these tags (S-31).
            Toggle("Use These Tags for New Projects", isOn: Binding(get: { usesDefault }, set: { on in
                MetadataTemplates.defaultTemplate = on ? m : nil
                usesDefault = on
            }))
        } label: { Label("Templates", systemImage: "doc.on.doc").labelStyle(.titleAndIcon) }
            .menuStyle(.button).buttonStyle(.noirLarge).menuIndicator(.hidden).fixedSize()
    }
}
