@_exported import APCore
import APGIF
import APPAG
import APSVGA
import APVAP

extension APPlaybackScene {
    public static func standard(configuration: APSceneConfiguration = .standard) -> APPlaybackScene {
        APPlaybackScene(
            adapters: [APPAGPlayer(), APVAPPlayer(), APSVGAPlayer(), APGIFPlayer()],
            configuration: configuration
        )
    }
}
