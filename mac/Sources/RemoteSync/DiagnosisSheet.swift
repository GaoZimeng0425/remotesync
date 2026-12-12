import RemoteSyncCore
import SwiftUI

/// 诊断一台设备能不能连上的那一页（SPEC §5.5「设备连接诊断」）。结果在 `AppModel.diagnosis` 里，这里只摆出来
struct DiagnosisSheet: View {
    @Environment(AppModel.self) private var model

    let peer: Peer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("诊断「\(peer.displayName)」")
                .font(.title2)
                .bold()
            Text("看连接卡在哪一步。只查不改：不发消息，不改设置。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            DiagnosisSteps(diagnosis: model.diagnosis, checking: model.isDiagnosing, mode: model.connectionMode)

            if let diagnosis = model.diagnosis, !model.isDiagnosing {
                Divider()
                Text(diagnosis.verdict)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("重新检查") {
                    Task { await model.diagnose(peer) }
                }
                .disabled(model.isDiagnosing)
                Button("好") {
                    model.peerPendingDiagnosis = nil
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task {
            await model.diagnose(peer)
        }
    }
}

/// 四步。四行一直占着位置，查完页面不跳
struct DiagnosisSteps: View {
    let diagnosis: ConnectionDiagnosis?
    let checking: Bool
    var mode: ConnectionMode = .tailscale

    /// Theme 里没有这么小的尺寸，每一步前面那个图标的边长写在这里
    private static let outcomeSymbolSize: CGFloat = 16

    var body: some View {
        ForEach(ConnectionDiagnosis.StepName.allCases) { name in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let shown = diagnosis?.steps.first(where: { $0.name == name }) {
                    Image(systemName: Self.symbol(shown.outcome))
                        .foregroundStyle(Self.color(shown.outcome))
                        .frame(width: Self.outcomeSymbolSize)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: Self.outcomeSymbolSize)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.title(mode))
                    Text(step(for: name)?.detail ?? (checking ? "正在检查…" : ""))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func step(for name: ConnectionDiagnosis.StepName) -> ConnectionDiagnosis.Step? {
        diagnosis?.steps.first { $0.name == name }
    }

    /// 成、提醒、败、跳过四种图标（SPEC §5.5）
    static func symbol(_ outcome: ConnectionDiagnosis.Outcome) -> String {
        switch outcome {
        case .ok: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .failed: "xmark.circle"
        case .skipped: "minus.circle"
        }
    }

    /// 系统的语义色。系统没有「提醒」这一档，用的是 orange
    static func color(_ outcome: ConnectionDiagnosis.Outcome) -> Color {
        switch outcome {
        case .ok: .green
        case .warning: .orange
        case .failed: .red
        case .skipped: .secondary
        }
    }
}
