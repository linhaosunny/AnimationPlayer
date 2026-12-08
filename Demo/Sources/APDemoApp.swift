import SwiftUI

@main
@MainActor
struct APDemoApp: App {
    var body: some Scene {
        WindowGroup {
            APDemoScreen()
                .preferredColorScheme(.dark)
        }
    }
}
