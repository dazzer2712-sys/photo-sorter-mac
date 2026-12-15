import Foundation
#if canImport(SwiftUI)
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import SorterCore

struct FolderBox: View {
    let title: String
    let hint: String
    let path: String
    let choose: () -> Void
    let onDrop: ([NSItemProvider]) -> Bool
    var disabled = false
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            HStack(spacing: 12) {
                Image(systemName: path.isEmpty ? "tray.and.arrow.down" : "folder.fill")
                    .font(.system(size: 26))
                    .foregroundColor(path.isEmpty ? .secondary : .accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    if path.isEmpty {
                        Text(hint).foregroundColor(.secondary)
                    } else {
                        Text((path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent).font(.body.weight(.medium))
                        Text(path).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer()
                Button("Choose…", action: choose).disabled(disabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10).fill(targeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6])).foregroundColor(targeted ? Color.accentColor : Color.secondary.opacity(0.5)))
            .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in disabled ? false : onDrop(providers) }
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Photo Sorter").font(.largeTitle.bold())
                    Text("Tidies photos and videos into year and month folders. Nothing is uploaded and nothing is ever deleted.")
                        .foregroundColor(.secondary)
                }

                FolderBox(title: "1. Your photos folder",
                          hint: "Drag your Toshiba drive (or a folder on it) here",
                          path: model.sourcePath,
                          choose: model.chooseSource,
                          onDrop: { model.drop(providers: $0, toSource: true) },
                          disabled: model.isBusy)

                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Put the Sorted folder in the same place as my photos (recommended)", isOn: $model.sameAsPhotos)
                        .disabled(model.isBusy)
                    if !model.sameAsPhotos {
                        FolderBox(title: "Put the Sorted folder in",
                                  hint: "Drag a folder here (it must be on the same disk)",
                                  path: model.destPath,
                                  choose: model.chooseDest,
                                  onDrop: { model.drop(providers: $0, toSource: false) },
                                  disabled: model.isBusy)
                    }
                }

                Toggle(isOn: $model.reviewHelpers) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Also set aside likely-blurry photos and pick the best shot of each burst")
                        Text("Optional and a bit slower. They are only moved into Sorted/_Review for you to look at, never deleted.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                .disabled(model.isBusy)

                buttons

                if model.isBusy { progressBox }

                statusBox

                if let p = model.plan, !model.isBusy { PreviewResults(plan: p) }

                helpBox
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 640, minHeight: 640)
        .alert("Sort your files now?", isPresented: $model.askSort) {
            Button("Sort") { model.sort() }
            Button("Not yet", role: .cancel) {}
        } message: {
            Text("This will move \(AppModel.n(model.plan?.moves.count ?? 0)) files into the Sorted folder. Nothing is deleted, and \"Undo last sort\" can put everything back.")
        }
        .alert("Put the last sort back?", isPresented: $model.askUndo) {
            Button("Put them back") { model.undo() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This puts \(AppModel.n(model.lastSort?.count ?? 0)) files back exactly where they came from. Nothing is deleted or overwritten.")
        }
    }

    var buttons: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button { model.preview() } label: { Label("Preview", systemImage: "eye").frame(minWidth: 90) }
                    .controlSize(.large)
                    .disabled(!model.canPreview)
                Button { model.askSort = true } label: { Label("Sort", systemImage: "arrow.right.circle.fill").frame(minWidth: 90) }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSort)
                Spacer()
                Button { model.askUndo = true } label: { Label("Undo last sort", systemImage: "arrow.uturn.backward") }
                    .controlSize(.large)
                    .disabled(!model.canUndo)
            }
            HStack(spacing: 10) {
                Button { model.openReport() } label: { Label("Open report", systemImage: "doc.text") }
                    .disabled(model.reportPath == nil)
                Button { model.showSorted() } label: { Label("Show Sorted folder", systemImage: "folder") }
                    .disabled(model.sortedFolder == nil || !FileManager.default.fileExists(atPath: model.sortedFolder ?? ""))
            }
            if model.canUndo, let l = model.lastSort {
                Text("Last sort: \(AppModel.n(l.count)) files moved (\(l.name.replacingOccurrences(of: "undo-log-", with: "").replacingOccurrences(of: ".tsv", with: "")))")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    var progressBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = model.progress {
                Text(p.phase).font(.headline)
                if let f = p.fraction {
                    ProgressView(value: f).progressViewStyle(.linear)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                HStack {
                    Text(p.detail.isEmpty && p.total > 0 ? "\(Int((p.fraction ?? 0) * 100))%" : p.detail).foregroundColor(.secondary)
                    Spacer()
                    if model.paused { Text("Paused").bold().foregroundColor(.orange) }
                    else { Text(AppModel.eta(p.etaSeconds)).foregroundColor(.secondary) }
                }
                .font(.callout)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            HStack {
                Button { model.togglePause() } label: { Label(model.paused ? "Resume" : "Pause", systemImage: model.paused ? "play.fill" : "pause.fill") }
                Button(role: .destructive) { model.cancel() } label: { Label("Stop", systemImage: "stop.fill") }
                Text("Stopping is safe: files already moved stay in their new place and Undo can put them back.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
    }

    var statusBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.isBusy {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: model.messageIsGood ? "checkmark.circle.fill" : "info.circle")
                        .foregroundColor(model.messageIsGood ? .green : .secondary)
                    Text(model.message).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let e = model.errorText {
                VStack(alignment: .leading, spacing: 6) {
                    Text(e).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
                    Button("Open Privacy & Security settings") { model.openPrivacySettings() }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.08)))
            }
        }
    }

    var helpBox: some View {
        DisclosureGroup("If the Mac can't see my drive or says 'not permitted'") {
            VStack(alignment: .leading, spacing: 6) {
                Text("The first time, macOS may ask whether Photo Sorter can access files on a removable volume. Click Allow.")
                Text("If it doesn't ask, or you said no: open System Settings > Privacy & Security > Files and Folders (or Full Disk Access), switch on Photo Sorter, then quit and reopen it.")
                Text("If it says it can't save to the drive, the drive is probably Windows (NTFS) format. A Mac can read those but not change them; see READ ME FIRST.txt.")
            }
            .font(.callout).foregroundColor(.secondary)
            .padding(.top, 4)
        }
    }
}

struct PreviewResults: View {
    let plan: Plan

    var body: some View {
        let s = plan.summary
        VStack(alignment: .leading, spacing: 10) {
            Text("Preview: what will happen").font(.headline)
            row("Photos and videos looked at", AppModel.n(s.newFiles))
            row("Will be sorted by year and month", AppModel.n(s.originals + (plan.options.reviewHelpers ? s.blurry : 0)))
            row("Edited pictures (kept apart, in _Edited)", AppModel.n(s.edited))
            row("Exact duplicates (moved to _Duplicates)", "\(AppModel.n(s.duplicates))" + (s.duplicates > 0 ? "  (\(bytes(s.duplicateBytes)))" : ""))
            if plan.options.reviewHelpers {
                row("Likely blurry (to _Review/Blurry)", AppModel.n(s.blurry))
                row("Bursts found (to _Review/Bursts)", "\(AppModel.n(s.burstGroups)) bursts, \(AppModel.n(s.burstFiles)) photos")
            }
            row("Couldn't be read (left alone)", AppModel.n(s.unreadable.count), warn: !s.unreadable.isEmpty)
            if !s.unreadable.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(s.unreadable.prefix(5).enumerated()), id: \.offset) { _, u in
                        Text("• \(u.path)").font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    if s.unreadable.count > 5 { Text("…and \(s.unreadable.count - 5) more (see the report)").font(.caption).foregroundColor(.secondary) }
                }.padding(.leading, 12)
            }
            if !s.years.isEmpty {
                Divider()
                Text("By year (photos and videos / edited)").font(.subheadline.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(s.years, id: \.self) { y in
                        let c = s.byYear[y]!
                        Text("\(y):  \(AppModel.n(c.originals)) / \(AppModel.n(c.edited))").font(.callout.monospacedDigit())
                    }
                }
            }
            Text("The full list is in the report. Press Sort when you're happy.").font(.caption).foregroundColor(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
    }

    func row(_ a: String, _ b: String, warn: Bool = false) -> some View {
        HStack {
            Text(a)
            Spacer()
            Text(b).font(.body.monospacedDigit().weight(.semibold)).foregroundColor(warn ? .orange : .primary)
        }
    }

    func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}
#endif
