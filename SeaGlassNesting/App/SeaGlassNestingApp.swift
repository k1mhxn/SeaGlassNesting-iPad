import SwiftUI

@main
struct SeaGlassNestingApp: App {
    @StateObject private var model = ExperienceModel()

    var body: some Scene {
        WindowGroup {
            ExperienceRootView(model: model)
                .preferredColorScheme(.light)
        }
    }
}
