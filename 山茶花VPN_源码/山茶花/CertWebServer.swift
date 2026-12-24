import Foundation
import Network

/// 在 127.0.0.1 上起一个一次性 HTTP 服务，把包里的 sxm666.cer 提供给 Safari 下载安装。
final class CertWebServer {
    static let shared = CertWebServer()

    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var certData: Data = Data()

    /// 读取 Bundle 里的证书（文件名 sxm666.cer）
    func loadCert() -> Data? {
        if let url = Bundle.main.url(forResource: "sxm666", withExtension: "cer"),
           let d = try? Data(contentsOf: url) {
            certData = d
            return d
        }
        return nil
    }

    /// 启动本地 HTTP 服务，返回端口
    func start() throws -> UInt16 {
        if let l = listener, port != 0 { return port }
        _ = loadCert()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        let sem = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { state in
            if case .ready = state { sem.signal() }
            if case .failed = state { sem.signal() }
        }
        l.start(queue: DispatchQueue(label: "certserver"))
        _ = sem.wait(timeout: .now() + 3)
        listener = l
        port = l.port?.rawValue ?? 0
        return port
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: DispatchQueue(label: "certserver.conn"))
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self = self else { conn.cancel(); return }
            let body = self.certData
            var header = "HTTP/1.1 200 OK\r\n"
            header += "Content-Type: application/x-x509-ca-cert\r\n"
            header += "Content-Disposition: attachment; filename=\"sxm666.cer\"\r\n"
            header += "Content-Length: \(body.count)\r\n"
            header += "Cache-Control: no-store\r\n"
            header += "Connection: close\r\n\r\n"
            var resp = Data(header.utf8)
            resp.append(body)
            conn.send(content: resp, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }
    }
}
