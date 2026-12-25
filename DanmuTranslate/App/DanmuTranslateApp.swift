import SwiftUI

@main
@MainActor
struct DanmuTranslateApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var pipeline: PipelineController

    init() {
        let settings = AppSettings()
        _settings = StateObject(wrappedValue: settings)
        _pipeline = StateObject(wrappedValue: PipelineController(settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(settings)
                .environmentObject(pipeline)
                .environmentObject(pipeline.store)
                .preferredColorScheme(.dark)
        }
    }
}
