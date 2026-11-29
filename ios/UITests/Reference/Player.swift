import AVKit
import UIKit

// Simulator control for diagnosing the system screen independently of Cirrus.
@main
final class ReferenceApp: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = ReferenceScene.self
        return config
    }
}

final class ReferenceScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let controller = AVPlayerViewController()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let item = AVPlayerItem(url: Bundle.main.url(forResource: "Reference tone", withExtension: "wav")!)
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = "Reference tone" as NSString
        item.externalMetadata = [title]
        controller.player = AVPlayer(playerItem: item)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        self.window = window
        window.makeKeyAndVisible()
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback)
            try audio.setActive(true)
            controller.player?.play()
        } catch { fatalError("Reference audio: \(error)") }
    }
}
