import SwiftUI
import UIKit

@main
struct JellyApp: App {
    @StateObject private var syncClient = JellySyncClient()
    @StateObject private var browser = BonjourHostBrowser()

    init() {
        UIApplication.shared.isIdleTimerDisabled = true
    }

    var body: some Scene {
        WindowGroup {
            RootStageView(syncClient: syncClient, browser: browser)
        }
    }
}
