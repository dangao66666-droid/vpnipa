# 山茶花 VPN（自写版，对照虫二端口/ xqvpn 的交互写的）

- 服务器：**103.236.55.246:1080**（SOCKS5，无认证）
- 连接成功后弹窗：`连接成功 — 是否前往 www.baidu.com 验证？`
  - 「去验证」→ 自动打开 `https://www.baidu.com`
  - 「取消」→ 关闭弹窗
- 证书：包内 `山茶花/Resources/sxm666.cer`（Charles Proxy CA，就是你要挂在 127.0.0.1 上的那份）
- 应用名 / 桌面名：`山茶花`（bundle id `com.shanchahua.vpn`，extension `com.shanchahua.vpn.tunnel`）

## 目录

```
project.yml                     XcodeGen 工程描述
山茶花/
  ShanChaHuaApp.swift           SwiftUI 入口
  ContentView.swift             主界面（连接 / 状态 / 证书安装三步）
  VPNManager.swift              NETunnelProvider 配置 + 连接 + 百度验证弹窗
  CertWebServer.swift           本地 127.0.0.1 HTTP 服务，提供 sxm666.cer
  Info.plist
  山茶花.entitlements
  Resources/sxm666.cer
山茶花Tunnel/
  PacketTunnelProvider.swift    NEPacketTunnelProvider + tun2socks（SOCKS5）
  Info.plist
  山茶花Tunnel.entitlements
```

## 生成工程（Mac 上）

```bash
brew install xcodegen
cd 山茶花
xcodegen generate
open ShanChaHua.xcodeproj
```

或者手建一个 iOS App 工程，把 `山茶花/` 作为主 target 源码、`山茶花Tunnel/` 作为 App Extension（Packet Tunnel），
`Info.plist`、entitlements 用本目录里的；主 target 要 Embed 这个扩展。

签名要求：需要带 **Network Extension** 权限的开发者证书（付费 Apple 开发者账号可在
Signing & Capabilities 里加 Network Extensions → 勾 Packet Tunnel；免费账号没有这个权限），
两个 target 的 App Group 用同一个（`group.com.shanchahua.vpn`）。

## 工作方式

1. 点「连接」→ `NEVPNManager` 写 `NETunnelProviderProtocol`
   （`providerConfiguration = {host: 103.236.55.246, port: 1080}`）→ `startVPNTunnel()`。
2. 扩展启动后 `setTunnelNetworkSettings`（10.8.0.1/24，DNS 8.8.8.8/1.1.1.1），
   `packetFlow` 逐包解析：
   - TCP → 每个 SYN 开一条到 SOCKS5（103.236.55.246:1080，`05 01 00` 无认证，`05 01 00 01` CONNECT）
     的 socket，自己回 SYN-ACK / 转发数据 / FIN；
   - UDP 只处理 53（DNS）：转成 DNS over TCP 走同一条 SOCKS5 再回给客户端；
     其它 UDP 丢弃（http 直播类不走 UDP，游戏里 UDP 语音/加速不走）。
3. 状态变成 `.connected` 时弹「是否前往 www.baidu.com 验证？」。

## 证书安装步骤（照抄虫二那套文案）

界面卡片标题：**端口根证书必须安装**（未装时）→ **已安装并开启完全信任**（装好点「我已安装完成」后）

1. **点下面的一键安装** —— 浏览器会自动打开，弹窗里点「允许」
   （App 在 127.0.0.1 随机端口起 HTTP 服务，回 `sxm666.cer`，`Content-Type: application/x-x509-ca-cert`）
2. **去装描述文件** —— 设置 → 通用 → VPN 与设备管理 → 点这份证书 → 安装
3. **打开完全信任** —— 设置 → 通用 → 关于本机 → 证书信任设置 → 打开开关

其它抄过来的提示文案：「只需安装一次，装好后进 App 不会再提醒」「未安装 · 部分加密校验会失败」
「证书数据异常，请重新安装 App」「打开失败，请手动进设置里安装」「我已安装完成」。

## 已知简化

原版的 `RuleEngine`（`[General]`/`[Rule]` 的 DOMAIN-KEYWORD、IP-CIDR、DST-PORT 分流）没照搬：
这个版本把所有 TCP 都走 SOCKS5，只有内网段排除直连；DNS 只有 UDP→TCP 兜底。
如果你要那套规则（anticheatexpert REJECT、gamesafe PROXY 等），下一轮把 `RuleEngine` 加回 `handlePacket` 前面即可。
