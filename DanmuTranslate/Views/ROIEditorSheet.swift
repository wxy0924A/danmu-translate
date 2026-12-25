import SwiftUI

struct ROISchematic: View {
    let roi: ROIConfig

    private let sampleComments = [
        "This song is such a vibe!",
        "omg I need this",
        "where is this from?",
        "lol same"
    ]

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.11, green: 0.13, blue: 0.21),
                                Color(red: 0.025, green: 0.03, blue: 0.055)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                VStack(spacing: 6) {
                    Text("TikTok")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("截图画面示意")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.white.opacity(0.35))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, geometry.size.height * 0.07)

                ForEach(sampleComments.indices, id: \.self) { index in
                    let step = geometry.size.height * roi.height / CGFloat(sampleComments.count + 1)
                    Text(sampleComments[index])
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                        .position(
                            x: geometry.size.width * 0.5,
                            y: geometry.size.height * roi.y + step * CGFloat(index + 1)
                        )
                }

                roiHighlight(in: geometry.size)

                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.black.opacity(0.70))
                    .frame(width: geometry.size.width * 0.28, height: geometry.size.height * 0.10)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(Color.white.opacity(0.22), lineWidth: 1)
                    )
                    .overlay(
                        Text("PiP")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.75))
                    )
                    .offset(x: geometry.size.width * 0.67, y: geometry.size.height * 0.83)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
        }
    }

    private func roiHighlight(in size: CGSize) -> some View {
        let width = size.width * roi.width
        let height = size.height * roi.height
        let x = size.width * roi.x
        let y = size.height * roi.y
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentMint.opacity(0.15))
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    Color.accentMint,
                    style: StrokeStyle(lineWidth: 1.6, dash: [5, 3])
                )
        }
        .frame(width: width, height: height)
        .offset(x: x, y: y)
    }
}

struct ROIEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ROIConfig
    private let onSave: (ROIConfig) -> Void

    init(initial: ROIConfig, onSave: @escaping (ROIConfig) -> Void) {
        _draft = State(initialValue: initial.clamped())
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ROISchematic(roi: draft)
                        .frame(width: 180, height: 320)
                        .padding(.top, 8)

                    Text("虚线框为送入 OCR 的固定区域。默认区域在屏幕中下部，并避开右下角画中画。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 14) {
                        sliderRow(title: "水平起点 X", value: draft.x, range: 0...0.70, keyPath: \.x)
                        sliderRow(title: "垂直起点 Y", value: draft.y, range: 0...0.92, keyPath: \.y)
                        sliderRow(title: "宽度", value: draft.width, range: 0.30...0.95, keyPath: \.width)
                        sliderRow(title: "高度", value: draft.height, range: 0.08...0.45, keyPath: \.height)
                    }
                    .cardSurface()

                    Button("恢复默认区域") {
                        draft = ROIConfig()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentMint)
                    .padding(.bottom, 8)
                }
                .padding(16)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("识别区域")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(draft)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func sliderRow(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        keyPath: WritableKeyPath<ROIConfig, Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text("\(Int((value * 100).rounded()))%")
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(value: binding(for: keyPath), in: range, step: 0.01)
                .tint(Color.accentMint)
        }
    }

    private func binding(for keyPath: WritableKeyPath<ROIConfig, Double>) -> Binding<Double> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { newValue in
                draft[keyPath: keyPath] = newValue
                draft = draft.clamped()
            }
        )
    }
}
