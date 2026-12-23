import SoniqueCore
import SwiftUI

/// Edit ▸ Labels ▸ Edit Labels…: every label as a row, with find and replace, import and export.
struct LabelEditorSheet: View {
    @Bindable var model: DocumentModel
    @State private var find = ""
    @State private var replace = ""
    @State private var matchCase = false
    @State private var confirmReplace = false
    @Environment(\.dismiss) private var dismiss

    private var matchCount: Int {
        guard !find.isEmpty else { return 0 }
        return model.project.tracks.filter { $0.kind == .label }.flatMap(\.labels).filter {
            matchCase ? $0.text.contains(find) : $0.text.localizedCaseInsensitiveContains(find)
        }.count
    }

    var body: some View {
        NoirSheet("Markers", systemImage: "tag", caption: "\(model.project.tracks.filter { $0.kind == .label }.flatMap(\.labels).count) MARKERS", width: .large,
                  primaryTitle: "Done", cancelTitle: nil, cancel: { dismiss() }, primary: { dismiss() }, secondary: {
                      Button { model.addLabelAtSelection() } label: { Label("Add Marker", systemImage: "plus") }.buttonStyle(.noirLarge)
                      Button { model.showImportPanel(kind: .labels) } label: { Label("Import", systemImage: "square.and.arrow.down") }.buttonStyle(.noirLarge)
                      Button { model.exportLabelsPanel() } label: { Label("Export", systemImage: "square.and.arrow.up") }.buttonStyle(.noirLarge)
                  }) {
            NoirSection("Find and Replace") {
                NoirRow("Find") { NoirSearchField("Find", text: $find).frame(maxWidth: 280) }
                NoirRow("Replace with") { TextField("Replace with", text: $replace).frame(maxWidth: 280) }
                NoirRow("Options") {
                    HStack(spacing: 12) {
                        NoirCheckbox("Match case", isOn: $matchCase)
                        Button(matchCount == 0 ? "Replace All" : "Replace All (\(matchCount))") { confirmReplace = true }
                            .buttonStyle(.noirCompact)
                            .disabled(matchCount == 0)
                    }
                }
            }
            LabelsTable(model: model, filter: find, matchCase: matchCase)
                .frame(height: 300)
                .noirTray(radius: Noir.radiusPanel)
        }
        .confirmationDialog("Replace \(matchCount) matches of “\(find)”?", isPresented: $confirmReplace) {
            Button("Replace All") { replaceAll() }
        } message: {
            Text("You can undo this.")
        }
    }

    private func replaceAll() {
        let f = find, r = replace, mc = matchCase
        model.edit("Replace in Markers") { p, _ in
            for ti in p.tracks.indices where p.tracks[ti].kind == .label {
                for li in p.tracks[ti].labels.indices {
                    p.tracks[ti].labels[li].text = p.tracks[ti].labels[li].text.replacingOccurrences(of: f, with: r, options: mc ? [] : [.caseInsensitive])
                }
            }
        }
    }
}

/// An analyzer's findings: values, a plot, labels it added, and copy or export of the text.
struct AnalysisReportSheet: View {
    @Bindable var model: DocumentModel
    let run: AnalysisRun?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NoirSheet(run?.effectName ?? "Analysis", systemImage: "waveform.badge.magnifyingglass", width: .medium,
                  primaryTitle: "Done", cancelTitle: nil, cancel: { dismiss() }, primary: { dismiss() }) {
            if (run?.reports ?? []).isEmpty {
                NoirEmptyState("There is nothing to report for this audio.", systemImage: "waveform.badge.magnifyingglass").frame(height: 160)
            }
            ForEach(Array((run?.reports ?? []).enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(r.track).font(Noir.sheetTitleFont).foregroundStyle(Noir.ink)
                        Spacer()
                        if let pass = r.report.passed {
                            Label(pass ? "Passes" : "Fails", systemImage: pass ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(pass ? Noir.ok : Noir.warn).font(.body.weight(.semibold))
                        }
                    }
                    NoirSection {
                        ForEach(r.report.lines, id: \.self) { line in
                            NoirRow(verbatim: line.label) { Text(line.value).font(Noir.label(12)).foregroundStyle(Noir.ink).textSelection(.enabled) }
                        }
                    }
                    if let plot = r.report.plot { ResponseGraphView(curve: plot).frame(height: 180) }
                    if !r.report.labels.isEmpty {
                        NoirNote(verbatim: "\(r.report.labels.count) markers were added to the “\(run?.effectName ?? "")” track.")
                    }
                    if let text = r.report.exportText {
                        HStack(spacing: 8) {
                            Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }.buttonStyle(.noirCompact)
                            Button("Export") { export(text) }.buttonStyle(.noirCompact)
                        }
                    }
                }
            }
        }
    }

    private func export(_ text: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(run?.effectName ?? "Analysis").txt"
        // It writes plain text, so it offers only plain text (S-37).
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { model.present(error) }
    }
}
