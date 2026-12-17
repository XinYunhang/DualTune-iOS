import SwiftUI
import PhotosUI
import ImageIO

struct LibraryCover: View {
    let playlist: Playlist
    var radius: CGFloat = 14
    var iconSize: CGFloat = 80
    @EnvironmentObject private var store: CrateStore
    @State private var local: UIImage?

    var body: some View {
        let url = store.edits[playlist.id]?.url
        Group {
            if let local, url != nil {
                Image(uiImage: local).resizable().scaledToFill()
            } else {
                PlaylistCoverView(playlist: playlist, cornerRadius: radius, likedIconSize: iconSize)
            }
        }
        .clipShape(.rect(cornerRadius: radius))
        .task(id: url) {
            guard let url else { local = nil; return }
            let image = await CratePress.shared.artwork(url)
            if !Task.isCancelled { local = image }
        }
    }
}

struct CrateEditor: View {
    let playlist: Playlist
    @ObservedObject var store: CrateStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var photo: PhotosPickerItem?
    @State private var jpeg: Data?
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?

    init(playlist: Playlist, store: CrateStore) {
        self.playlist = playlist
        self.store = store
        _name = State(initialValue: store.edits[playlist.id]?.name ?? playlist.displayTitleNormalized)
    }

    var body: some View {
        let pickerLabel = loading ? "正在处理…" : "从相册选择"
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 14) {
                        Group {
                            if let jpeg, let preview = UIImage(data: jpeg) {
                                Image(uiImage: preview).resizable().scaledToFill()
                            } else {
                                LibraryCover(playlist: playlist)
                            }
                        }
                        .frame(width: 176, height: 176)
                        .clipShape(.rect(cornerRadius: 14))
                        PhotosPicker(selection: $photo, matching: .images) {
                            Label(pickerLabel, systemImage: "photo")
                        }
                        .buttonStyle(.borderless)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    TextField("歌单名称", text: $name)
                } footer: {
                    Text("更改仅保存在这台设备上。")
                }
                Button("恢复默认封面与名称", role: .destructive) { save(reset: true) }
                    .disabled(store.edits[playlist.id] == nil && jpeg == nil && name == playlist.displayTitleNormalized)
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(saving)
            .navigationTitle("自定义封面与名称")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(reset: false) }.disabled(loading || saving)
                }
            }
            .task(id: photo) {
                guard let photo else { return }
                loading = true
                error = nil
                defer { if !Task.isCancelled { loading = false } }
                do {
                    guard let data = try await photo.loadTransferable(type: Data.self),
                          let bytes = await Self.compress(data) else { throw CocoaError(.fileReadCorruptFile) }
                    if !Task.isCancelled { jpeg = bytes }
                } catch {
                    if !Task.isCancelled { self.error = "无法读取图片，请重新选择。" }
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save(reset: Bool) {
        saving = true
        Task {
            do {
                try await store.save(playlist, name: name, jpeg: jpeg, reset: reset)
                dismiss()
            } catch {
                self.error = "保存失败，请检查可用空间后重试。"
                saving = false
            }
        }
    }

    private nonisolated static func compress(_ data: Data) async -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1400
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let side = min(image.width, image.height)
        let square = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
        guard let crop = image.cropping(to: square) else { return nil }
        return UIImage(cgImage: crop).jpegData(compressionQuality: 0.86)
    }
}
