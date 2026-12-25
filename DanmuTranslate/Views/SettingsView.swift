import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings

    @State private var isTesting = false
    @State private var testResult = ""
    @State private var testPassed = false

    private let testSource = "This song is such a vibe!"

    var body: some View {
        Form {
            deepSeekSection
            promptSection
            contractSection
            connectionTestSection
            privacySection
        }
        .scrollContentBackground(.hidden)
        .background(Color.appBackground.ignoresSafeArea())
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
    }

    // MARK: - DeepSeek

    private var deepSeekSection: some View {
        Section {
            SecureField("API Key", text: $settings.apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .textContentType(.password)

            TextField("模型", text: $settings.modelName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            TextField("接口地址", text: $settings.baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
        } header: {
            Text("DeepSeek")
        } footer: {
            Text("API Key 只保存在本机钥匙串。修改后自动保存。接口地址需为 HTTPS；默认使用 deepseek-chat，不建议填写推理模型。")
        }
        .listRowBackground(Color.cardBackground)
    }

    // MARK: - Translation style

    private var promptSection: some View {
        Section {
            TextEditor(text: $settings.customPrompt)
                .font(.subheadline)
                .frame(minHeight: 132)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.045))
                )

            HStack(alignment: .firstTextBaseline) {
                Button("恢复默认风格") {
                    settings.resetPrompt()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentMint)

                Spacer()

                Text("\(settings.customPrompt.count) 字")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("自定义风格")
        } footer: {
            Text("这里只影响译文风格。目标语言、忠实翻译和 JSON 输出协议由代码固定，自定义内容不能改变。")
        }
        .listRowBackground(Color.cardBackground)
    }

    // MARK: - Fixed protocol

    private var contractSection: some View {
        Section {
            contractRow("目标语言", "简体中文")
            contractRow("thinking", #"{"type":"disabled"}"#)
            contractRow("temperature", "0")
            contractRow("stream", "true")
            contractRow("max_tokens", "128（约 100–150 汉字）")
            contractRow("单条总时限", "稳定确认后 1.5 秒（含排队）")
            contractRow("翻译并发", "最多 2 条")
            contractRow("稳定判定", "2 帧一致；低置信 3 帧")
            contractRow("复核", "低置信候选裁剪后二次 OCR")
        } header: {
            Text("固定翻译协议")
        } footer: {
            Text("这些参数与实际请求体一致，设置页只做只读展示。修改上方风格不会改变这些参数。")
        }
        .listRowBackground(Color.cardBackground)
    }

    private func contractRow(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name)
                .font(.subheadline)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Connection test

    private var connectionTestSection: some View {
        Section {
            Button {
                runConnectionTest()
            } label: {
                HStack(spacing: 8) {
                    if isTesting {
                        ProgressView()
                            .tint(Color.accentMint)
                            .scaleEffect(0.8)
                    }
                    Text(isTesting ? "测试中…" : "测试连接与输出格式")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentMint)
                }
            }
            .disabled(isTesting || !settings.hasAPIKey)

            if !testResult.isEmpty {
                Text(testResult)
                    .font(.footnote)
                    .foregroundStyle(testPassed ? Color.accentMint : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("连接测试")
        } footer: {
            Text("使用真实接口发送一句英文测试文本，超时 15 秒。只有流式输出结束、JSON 解析和中文校验都通过时才算测试通过。")
        }
        .listRowBackground(Color.cardBackground)
    }

    private func runConnectionTest() {
        guard !isTesting else { return }
        isTesting = true
        testPassed = false
        testResult = "正在请求 DeepSeek…"

        let source = testSource
        Task { @MainActor in
            defer {
                isTesting = false
            }
            guard let options = settings.translationOptions(timeout: TranslationContract.testTimeout) else {
                testPassed = false
                testResult = "测试失败：请填写 API Key，并使用有效的 HTTPS 接口地址。"
                return
            }
            do {
                let raw = try await DeepSeekClient().translate(source: source, options: options)
                let translated = try TranslationValidator.validate(raw: raw, source: source)
                testPassed = true
                testResult = "测试通过：This song is such a vibe! → \(translated)"
            } catch {
                testPassed = false
                testResult = "测试失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Privacy

    private var privacySection: some View {
        Section {
            Text("屏幕图像只在 App Group 共享容器内短暂停留，仅用于本机 Vision OCR，不会上传到 DeepSeek 或任何其他服务器。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("只有识别出的字幕文本会发送到 DeepSeek 生成译文。应用不采集通讯录、位置、粘贴板或账号信息。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("画中画仅用于显示字幕；后台音频会话用于维持画中画和实时渲染，不播放声音、不录音。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("隐私与数据")
        }
        .listRowBackground(Color.cardBackground)
    }
}
