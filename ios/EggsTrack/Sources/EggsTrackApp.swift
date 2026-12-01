import SwiftUI

@main
struct EggsTrackApp: App {
    var body: some Scene {
        WindowGroup {
            WebContainer()
                .ignoresSafeArea()   // the page handles safe areas itself (viewport-fit=cover + env())
                .background(Color(uiColor: .systemGroupedBackground))
        }
    }
}
