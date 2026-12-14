import CoreImage
import RemoteSyncCore
import SwiftUI

struct AddPeerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var selected: TailscaleDevice?
    @State private var customHost = ""
    @State private var port: Int
    @State private var isPairing = false
    @State private var failure: String?
    @State private var showsQR = false

    init(defaultPort: Int) {
        _port = State(initialValue: defaultPort)
    }

    private struct Target {
        var host: String
        var platform: String?
        var addresses: [String]?
    }

    private var target: Target? {
        if let selected {
            return Target(host: selected.preferredHost, platform: selected.os, addresses: selected.addresses)
        }
        let host = customHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? nil : Target(host: host, platform: nil, addresses: nil)
    }

    /// 跟着连接方式走的几句和「读不读得出设备列表」都问链路
    private var link: any NetworkLink { model.link }

    private var intro: String { link.intro(showsQR: showsQR) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加设备")
                .font(.title2)
                .bold()
            Text(intro)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // 二维码展开时占掉设备列表的位置，两个都摆下弹窗会比默认窗口还高。读不出设备列表的网只有二维码
            if !link.discoversDevices || showsQR {
                qrHeader
                qrDetail
            } else {
                deviceList
            }

            Divider()

            HStack(spacing: 8) {
                TextField(link.addressPlaceholder, text: $customHost)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: customHost) { _, value in
                        if !value.isEmpty { selected = nil }
                    }
                TextField("端口", value: $port, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
            }

            if link.discoversDevices, !showsQR {
                Divider()
                qrHeader
            }

            if let failure {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if isPairing {
                    ProgressView()
                        .controlSize(.small)
                    Text("等待对方确认…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("发起配对") {
                    Task { await pair() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isPairing || target == nil)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task {
            // 读不出设备列表的网不用读
            if link.discoversDevices {
                await model.refreshTailscale()
            }
        }
        .pairingConfirmationAlert(model, insideAddPeerSheet: true)
    }

    @ViewBuilder private var deviceList: some View {
        if let error = model.tailscaleError {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if model.tailscale == nil {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在读取 Tailscale 设备…")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        } else {
            List(selection: $selected) {
                ForEach(model.tailscale?.peers ?? []) { device in
                    HStack(spacing: 10) {
                        Image(systemName: Theme.peerSymbol(device.os))
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.hostName)
                            Text(device.dnsLabel ?? device.addresses.first ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Circle()
                            .fill(device.online ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 6, height: 6)
                        Text(device.online ? "在线" : "离线")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(device)
                }
            }
            .listStyle(.inset)
            .frame(height: 190)
            .onChange(of: selected) { _, device in
                if device != nil { customHost = "" }
            }
        }
    }

    private var qrHeader: some View {
        HStack {
            Label("用手机或平板扫码添加这台 Mac", systemImage: "qrcode")
                .font(.callout)
            Spacer()
            // 读不出设备列表的网二维码直接展开，没有这个开关
            if link.discoversDevices {
                Button(showsQR ? "收起" : "显示二维码") {
                    showsQR.toggle()
                    // 列表收起来以后看不见选中的设备，它不该再当配对目标
                    if showsQR { selected = nil }
                }
            }
        }
    }

    @ViewBuilder private var qrDetail: some View {
        // 本机的地址要等设备列表读出来才有；读不出设备列表的网当场就有
        if link.discoversDevices, model.tailscale == nil, model.tailscaleError == nil {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在读取本机地址…")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        } else if model.pairCode == nil || (link.discoversDevices && model.tailscaleError != nil) {
            qrUnavailable
        } else if let code = model.pairCode, let text = code.json {
            qrCard(code, text: text)
        } else {
            qrUnavailable
        }
    }

    private var qrUnavailable: some View {
        Label(
            link.qrUnavailable,
            systemImage: "exclamationmark.triangle"
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func qrCard(_ code: PairCode, text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            PairQRCode(text: text)
                .padding(16)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 10) {
                Text("\(code.host):\(code.port)")
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                Text(link.qrCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
        }
    }

    private func pair() async {
        guard let target else { return }
        isPairing = true
        failure = nil
        defer { isPairing = false }
        let result = await model.pair(host: target.host, port: port, platform: target.platform, addresses: target.addresses)
        if result.ok {
            dismiss()
        } else {
            failure = result.error
        }
    }
}

/// 白底静区与最近邻放大放在视图层；CoreImage 出的原生图是每模块 1px
private struct PairQRCode: View {
    let text: String

    // 出一次码约 10 毫秒。存下来只在内容变化时重出，不然手填地址时每敲一个字都会重出一次
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        // 要用真正的容器：空的 Group 上挂的 frame 和 task 都不生效
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.none)
            } else if failed {
                Text("二维码生成失败。")
                    .font(.caption)
            }
        }
        .frame(width: 180, height: 180)
        .accessibilityLabel("配对二维码")
        .task(id: text) {
            if let made = QrCode.image(for: text).flatMap(Self.cgImage(of:)) {
                image = made
            } else {
                failed = true
            }
        }
    }

    private static func cgImage(of image: CIImage) -> CGImage? {
        CIContext().createCGImage(image, from: image.extent)
    }
}
