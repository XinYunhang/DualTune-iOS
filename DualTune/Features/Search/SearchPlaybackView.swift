import SwiftUI

/// Tab 4 ("搜索"): Unified dual-source search with segmented filter, local history pills,
/// and 48x48 rounded-artwork song rows.
struct SearchPlaybackView: View {
    @Bindable var coordinator: AppCoordinator

    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索歌曲、歌手或专辑", text: $coordinator.searchKeyword)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { triggerSearch() }
                    if !coordinator.searchKeyword.isEmpty {
                        Button {
                            coordinator.searchKeyword = ""
                            searchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("清空搜索")
                    }
                    if searchFocused {
                        Button("取消") { searchFocused = false }
                            .font(.subheadline)
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .glassEffect(.regular, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

                Picker("音源", selection: $coordinator.searchFilter) {
                    ForEach(SearchSourceFilter.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 10)

                contentBody
            }
            .scrollDismissesKeyboard(.interactively)
            .unifiedTabHeader("搜索", coordinator: coordinator)
            .onChange(of: coordinator.searchKeyword) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    coordinator.searchResults = []
                    coordinator.clearSearchErrors()
                }
            }
            .onChange(of: coordinator.searchFilter) { _, _ in
                if !coordinator.searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    triggerSearch()
                }
            }
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if coordinator.isSearching && coordinator.searchResults.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在检索双平台音源...")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if coordinator.searchResults.isEmpty && coordinator.searchPlatformErrors.isEmpty {
            idleHistoryView
        } else {
            List {
                if !coordinator.searchPlatformErrors.isEmpty {
                    Section {
                        ForEach(MusicPlatform.allCases) { platform in
                            if let error = coordinator.searchPlatformErrors[platform] {
                                platformErrorBanner(platform: platform, error: error)
                                    .listRowSeparator(.hidden)
                            }
                        }
                    }
                }

                Section {
                    ForEach(coordinator.searchResults) { track in
                        trackRow(track)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                } header: {
                    HStack {
                        Text("搜索结果（\(coordinator.searchResults.count)）")
                        if coordinator.isSearching {
                            Spacer()
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private var idleHistoryView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !coordinator.searchHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("搜索历史")
                                .font(.headline)
                                .foregroundStyle(Color.primary)
                            Spacer()
                            Button("清除") {
                                coordinator.clearSearchHistory()
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.secondary)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(coordinator.searchHistory, id: \.self) { term in
                                    Button {
                                        coordinator.searchKeyword = term
                                        triggerSearch()
                                    } label: {
                                        Text(term)
                                            .font(.subheadline)
                                            .foregroundStyle(Color.primary)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                            .glassEffect(.regular.interactive(), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                VStack(spacing: 10) {
                    Image(systemName: "music.magnifyingglass")
                        .font(.system(size: 36))
                        .foregroundStyle(Color.secondary)
                    Text("搜索双源曲库")
                        .font(.headline)
                        .foregroundStyle(Color.primary)
                    Text("输入歌名、歌手或专辑名，聚合检索网易云音乐与 QQ 音乐")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, coordinator.searchHistory.isEmpty ? 72 : 36)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
    }

    private func platformErrorBanner(platform: MusicPlatform, error: PlaybackError) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.orange)
                .font(.caption)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(platform.displayName)搜索异常（\(error.shortCode)）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.primary)
                Text(error.localizedDescription)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
            }

            Spacer()

            Button {
                coordinator.dismissSearchError(for: platform)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func trackRow(_ track: Track) -> some View {
        let isCurrent = coordinator.currentTrackID == track.id
        return HStack(spacing: 12) {
            Button {
                coordinator.playTrackFromSearch(track)
            } label: {
                HStack(spacing: 12) {
                    ArtworkThumbnailView(
                        url: track.coverURL,
                        cornerRadius: 8,
                        fallbackSymbol: "music.note"
                    )
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(track.title)
                                .font(.body.weight(isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                                .lineLimit(1)

                            if track.isTrial {
                                Text("试听")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.18))
                                    .foregroundStyle(Color.orange)
                                    .clipShape(Capsule())
                            }
                        }

                        Text("\(track.artistDisplay) · \(track.platform.shortTag) · \(track.formattedDuration)")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    coordinator.playNextTrack(track)
                } label: {
                    Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
                }

                Button {
                    coordinator.enqueueTrack(track)
                } label: {
                    Label("加入队列", systemImage: "text.append")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body)
                    .foregroundStyle(Color.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
    }

    private func triggerSearch() {
        searchFocused = false
        Task {
            await coordinator.performSearch()
        }
    }
}
