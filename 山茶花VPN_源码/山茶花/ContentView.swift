import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var vpn: VPNManager
    @State private var certMessage: String?
    @State private var certInstalled: Bool = UserDefaults.standard.bool(forKey: "cert_done")

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 18) {
                    statusCard
                    connectButton
                    certCard
                    Text("山茶花 · 103.236.55.246:1080 · SOCKS5")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                .padding()
            }
            .navigationTitle("山茶花")
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(statusText)
                    .font(.headline)
                Spacer()
            }
            if let e = vpn.lastError {
                Text(e).font(.caption).foregroundColor(.red)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var statusText: String {
        switch vpn.status {
        case .connected: return "已连接"
        case .connecting: return "连接中…"
        case .disconnecting: return "断开中…"
        case .reasserting: return "重连中…"
        case .invalid: return "未配置"
        default: return "未连接"
        }
    }

    private var statusColor: Color {
        switch vpn.status {
        case .connected: return .green
        case .connecting, .reasserting: return .orange
        default: return .gray
        }
    }

    private var connectButton: some View {
        Button(action: {
            if vpn.status == .connected || vpn.status == .connecting {
                vpn.stop()
            } else {
                vpn.start()
            }
        }) {
            Text(vpn.status == .connected ? "断开连接" : "连接")
                .font(.title3).bold()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
    }

    private var certCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: certInstalled ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                    .foregroundColor(certInstalled ? .green : .orange)
                Text(certInstalled ? "已安装并开启完全信任" : "端口根证书必须安装")
                    .font(.headline)
            }
            Text("只需安装一次，装好后进 App 不会再提醒")
                .font(.caption).foregroundColor(.secondary)

            step("1", "点下面的一键安装", "浏览器会自动打开，弹窗里点「允许」")
            step("2", "去装描述文件", "设置 → 通用 → VPN 与设备管理 → 点这份证书 → 安装")
            step("3", "打开完全信任", "设置 → 通用 → 关于本机 → 证书信任设置 → 打开开关")

            Button(action: installCert) {
                Text("一键安装")
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            .buttonStyle(.bordered)

            if let m = certMessage {
                Text(m).font(.caption).foregroundColor(.red)
            }

            Button(action: {
                certInstalled = true
                UserDefaults.standard.set(true, forKey: "cert_done")
            }) {
                Text("我已安装完成").font(.footnote)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private func step(_ n: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(n).font(.caption).bold()
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.accentColor.opacity(0.2)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline).bold()
                Text(detail).font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    private func installCert() {
        if CertWebServer.shared.loadCert() == nil {
            certMessage = "证书数据异常，请重新安装 App"
            return
        }
        do {
            let port = try CertWebServer.shared.start()
            guard port != 0, let url = URL(string: "http://127.0.0.1:\(port)/sxm666.cer") else {
                certMessage = "打开失败，请手动进设置里安装"
                return
            }
            UIApplication.shared.open(url)
        } catch {
            certMessage = "打开失败，请手动进设置里安装"
        }
    }
}
