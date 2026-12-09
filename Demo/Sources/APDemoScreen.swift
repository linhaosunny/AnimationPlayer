import SwiftUI
import AnimationPlayer
import UniformTypeIdentifiers

@MainActor
struct APDemoScreen: View {
    @StateObject private var model = APDemoModel()
    @State private var showFilePicker = false
    @State private var started = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                APDemoSelector(selection: $model.mode)
                    .accessibilityLabel("播放场景")
                controls
                metrics
                gallery
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(Color(red: 0.065, green: 0.085, blue: 0.13).ignoresSafeArea())
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url): model.pickedFile = url
            case .failure(let error): model.message = error.localizedDescription
            }
        }
        .onChange(of: model.mode) { _ in model.rebuild() }
        .onChange(of: model.format) { _ in model.rebuild() }
        .onChange(of: model.constrained) { _ in model.rebuild() }
        .onChange(of: model.source) { _ in
            model.stop()
        }
        .task {
            guard !started else { return }
            started = true
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-ap-smoke") {
                await model.runSmokeTest()
                return
            }
            #endif
            model.play()
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(Color.mint.opacity(0.16))
                Image(systemName: "play.rectangle").font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.mint)
            }
            .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text("AnimationPlayer")
                    .font(.system(size: 29, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text("PAG、VAP、SVGA 与 GIF 播放演示")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 13) {
            if model.mode != .mixed {
                APDemoSelector(selection: $model.format)
                    .accessibilityLabel("文件格式")
                APDemoSelector(selection: $model.source)
                    .accessibilityLabel("素材来源")

                switch model.source {
                case .bundled:
                    EmptyView()
                case .file:
                    Button {
                        showFilePicker = true
                    } label: {
                        Label(model.pickedFile?.lastPathComponent ?? "选择动画文件", systemImage: "folder")
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .tint(.mint)
                case .remote:
                    TextField("https://example.com/animation.\(model.format.fileExtension)", text: $model.remote)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .accessibilityIdentifier("APRemoteURL")
                        .padding(10)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                }
            }

            Toggle("替换模板图文", isOn: $model.useReplacements)
                .tint(.mint)
            if model.useReplacements {
                TextField("替换文字", text: $model.replacementText)
                    .accessibilityIdentifier("APReplacementText")
                    .padding(9)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                if model.mode == .mixed || !model.format.supportsReplacements {
                    Text("GIF 不支持图文替换；SVGA 仅支持图片槽，两者提交时自动跳过")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            APDemoToggleRow {
                Toggle("循环播放", isOn: $model.loops).tint(.mint)
                Toggle("低负载", isOn: $model.constrained).tint(.mint)
            }

            HStack(spacing: 10) {
                Button(action: { model.play() }) {
                    Label {
                        Text(model.mode == .single ? "播放" : "全部播放").fontWeight(.semibold)
                    } icon: {
                        Image(systemName: "play.fill")
                    }
                    .frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.borderedProminent)
                .tint(.mint)
                .foregroundStyle(Color.black)
                .accessibilityIdentifier("APPlay")
                Button(action: model.stop) {
                    Label {
                        Text("停止").fontWeight(.semibold)
                    } icon: {
                        Image(systemName: "stop.fill")
                    }
                    .frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .accessibilityIdentifier("APStop")
            }

            if let message = model.message {
                Text(message).font(.footnote).foregroundStyle(Color.orange)
            }
        }
        .font(.subheadline)
        .padding(14)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
    }

    private var metrics: some View {
        HStack(spacing: 8) {
            metric("播放中", value: model.snapshot.playingCount, color: .mint)
            metric("准备中", value: model.snapshot.preparingCount, color: .cyan)
            metric("待播放", value: model.snapshot.pendingCount, color: .orange)
        }
        .accessibilityIdentifier("APSceneMetrics")
    }

    private func metric(_ title: String, value: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value.formatted()).font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundStyle(color)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 9)
        .padding(.leading, 12)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private var gallery: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                 count: model.mode == .single ? 1 : 2), spacing: 10) {
            ForEach(model.tiles) { tile in
                APDemoCard(tile: tile, large: model.mode == .single, onVisibilityChange: model.refreshSnapshot)
            }
        }
    }
}

private struct APDemoSelector<Option>: View where Option: CaseIterable & RawRepresentable & Hashable,
                                                  Option.AllCases: RandomAccessCollection,
                                                  Option.RawValue == String {
    @Binding var selection: Option

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(Option.allCases, id: \.self) { option in
                Text(option.rawValue).tag(option)
            }
        }
        .pickerStyle(.segmented)
    }
}

private struct APDemoToggleRow<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        if dynamicType.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) { content }
        } else {
            HStack(spacing: 20) { content }
        }
    }
}

@MainActor
private struct APDemoCard: View {
    @ObservedObject var tile: APDemoTile
    let large: Bool
    let onVisibilityChange: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(tile.format.rawValue)
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(tile.format.color)
                Spacer()
                Button {
                    tile.toggleVisibility()
                    onVisibilityChange()
                } label: {
                    Image(systemName: tile.isVisible ? "eye" : "eye.slash")
                }
                .buttonStyle(.plain)
                .frame(minWidth: 36, minHeight: 28)
                .accessibilityLabel(tile.isVisible ? "隐藏播放器" : "显示播放器")
                .accessibilityIdentifier("APVisibility" + tile.format.rawValue)
            }
            APDemoPlayerSurface(player: tile.player)
                .frame(height: large ? 236 : 112)
                .opacity(tile.isVisible ? 1 : 0)
                .background(.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 9))
                .clipped()
            Text(tile.status)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(minHeight: 19, alignment: .topLeading)
                .accessibilityIdentifier("APStatus" + tile.format.rawValue)
        }
        .padding(10)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct APDemoPlayerSurface: UIViewRepresentable {
    let player: APPlayerView

    func makeUIView(context: Context) -> APPlayerView { player }
    func updateUIView(_ uiView: APPlayerView, context: Context) {}
}
