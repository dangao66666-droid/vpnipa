import Foundation
import NetworkExtension
import UIKit

final class VPNManager: ObservableObject {
    static let shared = VPNManager()

    static let providerBundleId = "com.shanchahua.vpn.tunnel"
    static let serverHost = "103.236.55.246"
    static let serverPort = 1080

    @Published var status: NEVPNStatus = .disconnected
    @Published var lastError: String?

    private let mgr = NEVPNManager.shared()
    private var promptedForThisConnection = false

    init() {
        NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            let st = self.mgr.connection.status
            self.status = st
            if st == .connected { self.onConnected() }
            if st != .connected { self.promptedForThisConnection = false }
        }
        status = mgr.connection.status
    }

    private func makeProtocol() -> NETunnelProviderProtocol {
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = VPNManager.providerBundleId
        proto.serverAddress = VPNManager.serverHost
        proto.providerConfiguration = [
            "host": VPNManager.serverHost,
            "port": VPNManager.serverPort
        ]
        return proto
    }

    private func installConfig(_ done: @escaping (Error?) -> Void) {
        mgr.loadFromPreferences { [weak self] _ in
            guard let self = self else { return }
            self.mgr.protocolConfiguration = self.makeProtocol()
            self.mgr.localizedDescription = "山茶花"
            self.mgr.isEnabled = true
            self.mgr.saveToPreferences { err in
                done(err)
            }
        }
    }

    func start() {
        lastError = nil
        promptedForThisConnection = false
        installConfig { [weak self] err in
            guard let self = self else { return }
            if let err = err { self.lastError = err.localizedDescription; return }
            do {
                try self.mgr.connection.startVPNTunnel()
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    func stop() {
        mgr.connection.stopVPNTunnel()
    }

    private func onConnected() {
        guard !promptedForThisConnection else { return }
        promptedForThisConnection = true
        DispatchQueue.main.async {
            self.askBaiduVerify()
        }
    }

    /// 连上之后弹「是否去 www.baidu.com 验证」，点「去验证」自动跳浏览器
    func askBaiduVerify() {
        guard let top = VPNManager.topViewController() else { return }
        let alert = UIAlertController(title: "连接成功",
                                      message: "是否前往 www.baidu.com 验证？",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "去验证", style: .default) { _ in
            if let url = URL(string: "https://www.baidu.com") {
                UIApplication.shared.open(url)
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        top.present(alert, animated: true)
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let win = scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var vc = win?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }
}
