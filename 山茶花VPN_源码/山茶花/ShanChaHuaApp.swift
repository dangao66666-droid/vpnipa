import SwiftUI

@main
struct ShanChaHuaApp: App {
    @StateObject private var vpn = VPNManager.shared
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(vpn)
        }
    }
}
