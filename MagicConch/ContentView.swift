import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ConchStageContainer()
            .ignoresSafeArea()
            .statusBarHidden(true)
            .persistentSystemOverlays(.hidden)
            .onChange(of: scenePhase) { newPhase in
                if newPhase != .active {
                    NotificationCenter.default.post(name: NSNotification.Name("MagicConchStopAudio"), object: nil)
                } else {
                    NotificationCenter.default.post(name: NSNotification.Name("MagicConchResumeAudio"), object: nil)
                }
            }
    }
}
