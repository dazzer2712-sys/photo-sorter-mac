import Foundation
#if canImport(SwiftUI)
import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct PhotoSorterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Photo Sorter") {
            ContentView(model: model)
        }
        .defaultSize(width: 720, height: 780)
    }
}
#else
@main struct NotOnThisComputer { static func main() { print("The Photo Sorter window only runs on a Mac.") } }
#endif
