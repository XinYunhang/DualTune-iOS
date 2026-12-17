import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lazy `.log` file transfer descriptor so `ShareLink` generates the export file only when shared.
struct LogFileTransfer: Transferable, Sendable {
    let category: LogCategory?
    let exactLevel: LogLevel?
    let keyword: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { transfer in
            let fileURL = try AppLogger.shared.prepareExportFileURL(
                category: transfer.category,
                exactLevel: transfer.exactLevel,
                keyword: transfer.keyword
            )
            return SentTransferredFile(fileURL)
        }
    }
}

/// Tab 4: Live monospace diagnostic log console with category/level filters, copy, and `.log` export.
struct LogConsoleView: View {
    @ObservedObject var logger: AppLogger

    var embedsInNavigationStack: Bool = false

    @State private var selectedCategory: LogCategory? = nil
    @State private var selectedLevel: LogLevel? = nil
    @State private var keyword: String = ""
    @State private var autoScroll: Bool = true
    @State private var copiedFeedback: Bool = false

    private var filteredEntries: [LogEntry] {
        AppLogger.filter(
            logger.entries,
            category: selectedCategory,
            exactLevel: selectedLevel,
            keyword: keyword
        )
    }

    var body: some View {
        if embedsInNavigationStack {
            NavigationStack {
                consoleContent
            }
        } else {
            consoleContent
        }
    }

    private var consoleContent: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            logStreamBody
        }
        .navigationTitle("日志控制台（\(filteredEntries.count)）")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    copyAllFilteredLogs()
                } label: {
                    Label(
                        copiedFeedback ? "已复制" : "复制",
                        systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
                    )
                }

                ShareLink(
                    item: LogFileTransfer(
                        category: selectedCategory,
                        exactLevel: selectedLevel,
                        keyword: keyword
                    ),
                    preview: SharePreview("DualTune 日志 (.log)")
                ) {
                    Label("导出", systemImage: "square.and.arrow.up")
                }

                Button(role: .destructive) {
                    logger.clearLogs()
                } label: {
                    Label("清空", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Filters

    private var filterBar: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    categoryChip(nil, title: "全部模块")
                    ForEach(LogCategory.allCases) { category in
                        categoryChip(category, title: category.rawValue)
                    }
                }
                .padding(.horizontal, 12)
            }

            HStack(spacing: 8) {
                Menu {
                    Button("全部级别") {
                        selectedLevel = nil
                    }
                    ForEach(LogLevel.allCases) { level in
                        Button(level.label) {
                            selectedLevel = level
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(selectedLevel?.label ?? "全部级别")
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("搜索关键字...", text: $keyword)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                Toggle("自动滚底", isOn: $autoScroll)
                    .toggleStyle(.button)
                    .font(.caption)
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 8)
    }

    private func categoryChip(_ category: LogCategory?, title: String) -> some View {
        let isSelected = selectedCategory == category
        return Button {
            selectedCategory = category
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground))
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Log Stream

    @ViewBuilder
    private var logStreamBody: some View {
        if filteredEntries.isEmpty {
            ContentUnavailableView(
                "暂无匹配日志",
                systemImage: "terminal",
                description: Text("执行搜索、登录或播放操作后，实时结构化日志将在此显示。")
            )
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(filteredEntries) { entry in
                            Text(entry.formattedLine)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(color(for: entry.level))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(rowBackground(for: entry.level))
                                .id(entry.id)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .onChange(of: filteredEntries.last?.id) { _, lastID in
                    guard autoScroll, let lastID else { return }
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
        }
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .debug:
            return .secondary
        case .info:
            return .primary
        case .warn:
            return .orange
        case .error:
            return .red
        }
    }

    private func rowBackground(for level: LogLevel) -> Color {
        switch level {
        case .warn:
            return Color.orange.opacity(0.06)
        case .error:
            return Color.red.opacity(0.08)
        default:
            return .clear
        }
    }

    private func copyAllFilteredLogs() {
        let text = logger.exportPlainText(
            category: selectedCategory,
            exactLevel: selectedLevel,
            keyword: keyword
        )
        UIPasteboard.general.string = text
        copiedFeedback = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copiedFeedback = false
        }
    }
}
