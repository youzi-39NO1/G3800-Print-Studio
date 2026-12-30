import SwiftUI
import G3800Core

struct SetupAssistantView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                IconTile(source: .printer, size: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text("打印环境")
                        .font(.title2.weight(.semibold))
                    Text("确认驱动、打印机与系统打印入口均已就绪。")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 26)
            .padding(.bottom, 18)

            Divider()

            VStack(spacing: 0) {
                row(
                    ok: appState.envCheck.canonRasterDriverInstalled,
                    title: "佳能打印驱动",
                    detail: appState.envCheck.canonRasterDriverInstalled
                        ? "已安装。"
                        : "需要先安装佳能官方的 G3000 系列 CUPS 驱动。",
                    actionTitle: appState.envCheck.canonRasterDriverInstalled ? nil : "下载…"
                ) {
                    CUPSService.shared.openCanonDriverDownloadPage()
                }

                Divider().padding(.leading, 36)

                row(
                    ok: appState.envCheck.hasAnyCanonQueue,
                    title: "打印机",
                    detail: queueDetail,
                    actionTitle: appState.envCheck.hasAnyCanonQueue ? nil : "打开设置…"
                ) {
                    CUPSService.shared.openSystemPrinterSettings()
                }

                Divider().padding(.leading, 36)

                row(
                    ok: appState.envCheck.canonCommandFilterInstalled,
                    title: "维护组件",
                    detail: appState.envCheck.canonCommandFilterInstalled
                        ? "清洗、喷嘴检查等功能可用。"
                        : "随佳能驱动一并安装。",
                    actionTitle: nil
                ) {}

                Divider().padding(.leading, 36)

                row(
                    ok: appState.virtualPrinterInstalled,
                    optional: true,
                    title: "系统打印接管",
                    detail: virtualDetail,
                    actionTitle: appState.virtualPrinterInstalled
                        ? (appState.virtualPrinterIsDefault ? nil : "设为默认")
                        : "启用"
                ) {
                    Task {
                        if appState.virtualPrinterInstalled {
                            await appState.setVirtualPrinterAsDefault()
                        } else {
                            await appState.installVirtualPrinter(setAsDefault: true)
                        }
                    }
                }

                Divider().padding(.leading, 36)

                row(
                    ok: appState.pdfServiceStatus == .installedValid,
                    optional: true,
                    title: "PDF 菜单入口",
                    detail: pdfDetail,
                    actionTitle: appState.pdfServiceStatus == .installedValid ? nil : (appState.isPDFServiceInstalled ? "更新" : "安装")
                ) {
                    appState.installOrRepairPDFService()
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 6)

            Divider()

            HStack {
                Text("建议将本应用放在「应用程序」文件夹中使用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重新检查") {
                    Task { await appState.refreshPrinters(checkEnv: true) }
                }
                Button("完成") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
        }
        .frame(width: 580)
    }

    private var queueDetail: String {
        if let p = appState.printers.first(where: { $0.isCanon }) {
            return "\(p.shortName) · \(p.connectionLabel) · \(p.state.label)"
        }
        if let usb = appState.envCheck.detectedUSBCanon {
            return "已通过 USB 连接 \(usb.modelName)，但尚未添加到系统。"
        }
        return "连接 G3800 后，在系统设置中添加打印机。"
    }

    private var virtualDetail: String {
        if appState.virtualPrinterInstalled {
            return appState.virtualPrinterIsDefault ? "已启用，按 ⌘P 打印即可进入本工具。" : "已启用，尚未设为默认打印机。"
        }
        return "在任意应用中按 ⌘P 打印时，转到本工具进行双面打印。"
    }

    private var pdfDetail: String {
        switch appState.pdfServiceStatus {
        case .installedValid: return "已安装。"
        case .notInstalled: return "在打印对话框的 PDF 菜单中提供本工具。"
        case .installedStale: return "应用位置已变更，需要更新。"
        }
    }

    private func row(
        ok: Bool,
        optional: Bool = false,
        title: String,
        detail: String,
        actionTitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: ok ? "checkmark.circle.fill" : (optional ? "circle" : "exclamationmark.circle.fill"))
                .font(.system(size: 15))
                .foregroundStyle(ok ? Color.green : (optional ? Color.secondary : Color.orange))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            if let actionTitle {
                Button(actionTitle, action: action)
            }
        }
        .padding(.vertical, 13)
    }
}
