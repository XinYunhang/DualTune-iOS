import SwiftUI

/// Tab 1: Unified dual-source search & immediate playback view.
struct SearchPlaybackView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    @ObservedObject var sleepTimer: SleepTimerManager

    @FocusState private var searchFieldFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchHeaderBar
                Divider()
                contentBody
            }
            .navigationTitle("搜索与播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("播放测试流") {
                        coordinator.playPublicTestStreams()
                    }
                    .font(.caption.weight(.medium))
                }
            }
            .safeAreaInset(edge: .bottom) {
                MiniPlayerBarView(
                    audioEngine: audioEngine,
                    sleepTimer: sleepTimer
                ) {
                    coordinator.isPresentingPlayerSheet = true
                }
            }
        }
    }

    // MARK: - Search Controls

    private var searchHeaderBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索歌曲 / 歌手", text: $coordinator.searchKeyword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($searchFieldFocused)
                        .onSubmit {
                            triggerSearch()
                        }

                    if !coordinator.searchKeyword.isEmpty {
                        Button {
                            coordinator.searchKeyword = ""
                            coordinator.searchResults = []
                            coordinator.clearSearchErrors()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                Button("搜索") {
                    searchFieldFocused = false
                    triggerSearch()
                }
                .buttonStyle(.borderedProminent)
                .disabled(coordinator.searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || coordinator.isSearching)
            }

            Picker("音源", selection: $coordinator.searchFilter) {
                ForEach(SearchSourceFilter.allCases) { filter in
                    Text(filter.displayName).tag(filter)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Results & Non-Blocking Error Banners

    @ViewBuilder
    private var contentBody: some View {
        if coordinator.isSearching && coordinator.searchResults.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在并发检索音源...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if coordinator.searchResults.isEmpty && coordinator.searchPlatformErrors.isEmpty {
            ContentUnavailableView(
                "搜索双源音乐",
                systemImage: "music.magnifyingglass",
                description: Text("支持网易云音乐与 QQ 音乐聚合检索；未登录时也可点击右上角「播放测试流」验证播放器与后台保活。")
            )
        } else {
            List {
                if !coordinator.searchPlatformErrors.isEmpty {
                    Section {
                        ForEach(MusicPlatform.allCases) { platform in
                            if let error = coordinator.searchPlatformErrors[platform] {
                                platformErrorBanner(platform: platform, error: error)
                            }
                        }
                    }
                }

                Section {
                    ForEach(coordinator.searchResults) { track in
                        trackRow(track)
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

    private func platformErrorBanner(platform: MusicPlatform, error: PlaybackError) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(platform.shortTag) 搜索异常（\(error.shortCode)）")
                    .font(.caption.weight(.semibold))
                Text(error.localizedDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                coordinator.dismissSearchError(for: platform)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.orange.opacity(0.08))
    }

    private func trackRow(_ track: Track) -> some View {
        let isCurrent = audioEngine.snapshot.currentTrack?.id == track.id
        return HStack(spacing: 10) {
            Button {
                coordinator.playTrackFromSearch(track)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(track.title)
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                            .lineLimit(1)

                        Text(track.platform.shortTag)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(track.platform == .netease ? Color.red.opacity(0.14) : Color.green.opacity(0.14))
                            .foregroundStyle(track.platform == .netease ? .red : .green)
                            .clipShape(RoundedRectangle(cornerRadius: 4))

                        if track.requiresVIP {
                            Text("VIP")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.yellow.opacity(0.22))
                                .foregroundStyle(.orange)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }

                    HStack(spacing: 6) {
                        Text(track.artistDisplay)
                            .lineLimit(1)
                        Text("·")
                        Text(track.formattedDuration)
                            .monospacedDigit()
                        Text("·")
                        Text(track.availableQuality.displayLabel)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                coordinator.enqueueTrack(track)
            } label: {
                Image(systemName: "plus.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("加入队列")
        }
        .padding(.vertical, 2)
    }

    private func triggerSearch() {
        Task {
            await coordinator.performSearch()
        }
    }
}
