import SwiftUI

@main
struct RecorderApp: App {
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.text)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.becameActive()
            case .background: model.enteredBackground()
            default: break
            }
        }
        #if os(iOS)
        .backgroundTask(.appRefresh(AppModel.refreshTaskID)) { [model] in
            await model.backgroundRefresh()
        }
        #endif
    }
}
