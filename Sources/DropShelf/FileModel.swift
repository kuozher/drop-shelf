import SwiftUI
import QuickLookThumbnailing

struct FileItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    var thumbnail: NSImage?

    var fileName: String {
        url.lastPathComponent
    }
}

class FileShelfViewModel: ObservableObject {
    @Published var files: [FileItem] = []
    @Published var selectedIds: Set<UUID> = []
    @Published var showingSettings = false

    var selectedFiles: [FileItem] {
        files.filter { selectedIds.contains($0.id) }
    }

    var selectedCount: Int {
        selectedIds.count
    }

    private var selectionAnchorIndex: Int?

    func selectItem(_ id: UUID, cumulative: Bool, shift: Bool) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }

        if shift, let anchor = selectionAnchorIndex, anchor < files.count {
            let range = anchor < index ? anchor...index : index...anchor
            let idsInRange = files[range].map { $0.id }

            if cumulative {
                selectedIds.formUnion(idsInRange)
            } else {
                selectedIds = Set(idsInRange)
            }
        } else if cumulative {
            if selectedIds.contains(id) {
                selectedIds.remove(id)
            } else {
                selectedIds.insert(id)
            }
            selectionAnchorIndex = index
        } else {
            selectedIds = [id]
            selectionAnchorIndex = index
        }
    }

    func selectAll() {
        selectedIds = Set(files.map { $0.id })
    }

    func setSelection(_ ids: Set<UUID>) {
        guard selectedIds != ids else { return }
        selectedIds = ids
        if let firstSelectedIndex = files.firstIndex(where: { ids.contains($0.id) }) {
            selectionAnchorIndex = firstSelectedIndex
        } else {
            selectionAnchorIndex = nil
        }
    }

    func deselectAll() {
        selectedIds.removeAll()
        selectionAnchorIndex = nil
    }

    func addFile(url: URL) {
        guard !files.contains(where: { $0.url == url }) else { return }

        let newItem = FileItem(url: url)
        files.append(newItem)
        generateThumbnail(for: url)
    }

    func removeFile(withURL url: URL) {
        guard let removedIndex = files.firstIndex(where: { $0.url == url }) else { return }
        let removedId = files[removedIndex].id
        files.remove(at: removedIndex)
        selectedIds.remove(removedId)

        if let anchor = selectionAnchorIndex {
            if anchor == removedIndex {
                selectionAnchorIndex = nil
            } else if removedIndex < anchor {
                selectionAnchorIndex = anchor - 1
            }
            if let updated = selectionAnchorIndex, updated >= files.count {
                selectionAnchorIndex = nil
            }
        }
    }

    func clearAll() {
        files.removeAll()
        selectedIds.removeAll()
        selectionAnchorIndex = nil
    }

    private func generateThumbnail(for url: URL) {
        let size = CGSize(width: 80, height: 80)
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)

        QLThumbnailGenerator.shared.generateRepresentations(for: request) { [weak self] representation, _, _ in
            guard let thumb = representation?.nsImage else { return }
            DispatchQueue.main.async {
                guard let self = self,
                      let index = self.files.firstIndex(where: { $0.url == url }) else { return }
                self.files[index].thumbnail = thumb
            }
        }
    }
}
