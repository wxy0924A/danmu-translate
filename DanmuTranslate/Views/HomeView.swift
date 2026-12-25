import SwiftUI
import Combine
import UIKit

struct HomeView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var pipeline: PipelineController
    @EnvironmentObject private var store: SubtitleStore

    @State private var showROIEditor = false
    @State private var alertMessage = ""
    @State private var showAlert = false
    @State private var broadcastTrigger = 0

    @State private var pipActive = false
    @State private var pipStatus = "画中画未开启"
    @State private var pipStarting = false

    private var broadcastBundleID: String? {
        Bundle.main.bundleIdentifier.map { $0 + ".broadcast" }
    }

    private var statusColor: Color {
        if !pipeline.isRunning { return .gray }
        if pipeline.isFrameStale || !settings.hasAPIKey { return .orange }
        return .accentMint
    }

    private var visibleEntries: [SubtitleEntry] {
        store.visibleEntries
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    header
                    if !settings.hasAPIKey {
                        missingKeyBanner
                    } else if let error = pipeline.lastError, !error.isEmpty {
                        warningBanner(error)
                    }
                    statusCard
                    actionCard
                    roiCard
                    livePreviewCard
                    subtitlesCard
                    statsCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.appBackground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .accessibilityLabel("设置")
                }
            }
            .sheet(isPresented: $showROIEditor) {
                ROIEditorSheet(initial: settings.roi) { newROI in
                    settings.updateROI(newROI)
                }
            }
            .onReceive(pipeline.pip.$isActive) { value in
                pipActive = value
            }
            .onReceive(pipeline.pip.$statusText) { value in
                pipStatus = value
            }
            .onReceive(pipeline.pip.$isStarting) { value in
                pipStarting = value
            }
            .alert("提示", isPresented: $showAlert) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
        }
    }

    // MARK: - Header and banners

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("弹幕译")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text("TikTok 固定弹幕区 → 简体中文，画中画显示")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(settings.hasAPIKey ? "DeepSeek 已配置" : "未配置 API Key")
                .font(.caption.weight(.semibold))
                .foregroundStyle(settings.hasAPIKey ? Color.accentMint : Color.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.06)))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var missingKeyBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("未配置 DeepSeek API Key，系统只显示 OCR 原文。")
                .font(.footnote)
                .foregroundStyle(.orange.opacity(0.95))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            NavigationLink {
                SettingsView()
            } label: {
                Text("去设置")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.accentMint)
                    .padding(.vertical, 4)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.orange.opacity(0.25), lineWidth: 1)
        )
    }

    private func warningBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .padding(.top, 2)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.orange.opacity(0.95))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.orange.opacity(0.10))
        )
    }

    // MARK: - Status card

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 9, height: 9)
                Text("运行状态")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(pipeline.isRunning ? "运行中" : "未启动")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
            }

            Text(pipeline.statusText)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)

            SubtitlePiPPictureView(controller: pipeline.pip)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
                )

            HStack(spacing: 8) {
                Label(pipStatus, systemImage: "pip")
                Spacer(minLength: 0)
                if let lastOCRAt = pipeline.lastOCRAt {
                    Text("OCR \(lastOCRAt.formatted(date: .omitted, time: .standard))")
                } else {
                    Text("OCR —")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)

            Text("画中画窗口内显示译文；主屏继续停留在 TikTok。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .cardSurface()
    }

    // MARK: - Actions

    private var actionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("操作")
                .font(.headline)
                .foregroundStyle(.white)

            Button {
                startAll()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                    Text(pipeline.isRunning ? "重新开启画中画" : "启动翻译")
                    if pipStarting {
                        ProgressView()
                            .tint(.black)
                            .scaleEffect(0.75)
                    }
                }
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(pipStarting)

            Button {
                openBroadcastPicker()
            } label: {
                Label("开启屏幕共享", systemImage: "record.circle")
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .overlay(alignment: .bottomTrailing) {
                SystemBroadcastPicker(
                    trigger: broadcastTrigger,
                    preferredExtension: broadcastBundleID
                )
                .frame(width: 4, height: 4)
                .opacity(0.02)
                .allowsHitTesting(false)
            }

            if pipeline.isRunning {
                Button {
                    pipeline.stopAll()
                } label: {
                    Label("停止全部", systemImage: "stop.fill")
                }
                .buttonStyle(SecondaryActionButtonStyle())
            }

            Text("顺序：启动翻译 → 等画中画出现 → 开启屏幕共享并选择「弹幕译屏幕共享」→ 打开 TikTok。每次新直播重新开始屏幕共享即可。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardSurface()
    }

    private func startAll() {
        if !pipeline.isRunning {
            pipeline.start()
        }
        Task {
            await pipeline.pip.start()
        }
    }

    private func openBroadcastPicker() {
        guard pipActive else {
            alertMessage = "请先点击「启动翻译」，等画中画开启后再开始屏幕共享。"
            showAlert = true
            return
        }
        broadcastTrigger += 1
    }

    // MARK: - ROI card

    private var roiCard: some View {
        HStack(alignment: .top, spacing: 14) {
            ROISchematic(roi: settings.roi)
                .frame(width: 132, height: 235)

            VStack(alignment: .leading, spacing: 8) {
                Text("识别区域")
                    .font(.headline)
                    .foregroundStyle(.white)

                Text("默认在屏幕中下部，避开右下角画中画。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(roiSummary)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)

                Button("调整识别区域") {
                    showROIEditor = true
                }
                .buttonStyle(SecondaryActionButtonStyle())

                Text("配置对广播扩展实时生效。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cardSurface()
    }

    private var roiSummary: String {
        let roi = settings.roi
        return String(
            format: "X %.0f%%  Y %.0f%%\n宽 %.0f%%  高 %.0f%%",
            roi.x * 100,
            roi.y * 100,
            roi.width * 100,
            roi.height * 100
        )
    }

    // MARK: - Live preview

    private var livePreviewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("实时裁剪预览")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text("帧年龄 \(pipeline.lastFrameAgeText)")
                    .font(.caption)
                    .foregroundStyle(pipeline.isFrameStale ? Color.orange : Color.secondary)
            }

            if let preview = pipeline.lastFramePreview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 190)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(0.30))
                    .frame(height: 120)
                    .overlay(
                        VStack(spacing: 8) {
                            Image(systemName: "rectangle.dashed")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("启动屏幕共享后显示裁剪画面")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    )
            }

            Text("这是广播扩展送入 OCR 的固定区域图像。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .cardSurface()
    }

    // MARK: - Recent subtitles

    private var subtitlesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("最近字幕")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text("画中画同步 · 最多 2 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if visibleEntries.isEmpty {
                Text("还没有字幕。译文验证通过后显示约 3 秒。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(visibleEntries) { entry in
                    subtitleRow(entry)
                }
            }
        }
        .cardSurface()
    }

    private func subtitleRow(_ entry: SubtitleEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(entry.kind.badge)
                .font(.caption.weight(.bold))
                .foregroundStyle(entry.kind == .unconfirmed ? Color.white : Color.black)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(subtitleBadgeColor(entry.kind)))
                .fixedSize()
            Text(entry.text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.94))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Stats

    private var statsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本次统计")
                .font(.headline)
                .foregroundStyle(.white)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8, alignment: .leading),
                    GridItem(.flexible(), spacing: 8, alignment: .leading)
                ],
                alignment: .leading,
                spacing: 8
            ) {
                statItem("OCR 帧", pipeline.stats.ocrFrames)
                statItem("稳定候选", pipeline.stats.stable)
                statItem("译文", pipeline.stats.translated)
                statItem("原文直出", pipeline.stats.passthrough)
                statItem("原文回退", pipeline.stats.fallback)
                statItem("未确认", pipeline.stats.unconfirmed)
                statItem("缓存命中", pipeline.stats.cached)
                statItem("丢弃/过期", pipeline.stats.dropped)
                statItem("排队", pipeline.queueCount)
                statItem("翻译中", pipeline.activeCount)
            }
        }
        .cardSurface()
    }

    private func statItem(_ title: String, _ value: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text("\(value)")
                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))
        }
    }
}
