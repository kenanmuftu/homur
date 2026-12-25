import SwiftUI

@main
struct HomurApp: App {
    var body: some Scene {
        WindowGroup {
            FaceView()
                .ignoresSafeArea()
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        }
    }
}

struct FaceView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> FaceController { FaceController() }
    func updateUIViewController(_ controller: FaceController, context: Context) {}
}
