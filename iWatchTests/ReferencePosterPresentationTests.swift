import Testing
@testable import iWatch

struct ReferencePosterPresentationTests {
    @Test
    func experimentalPosterFadeNeverOverridesReduceMotion() {
        #expect(ArtworkNavigationStyle.posterFade.resolved(
            reduceMotion: true, hasSource: true, crossFadeSupported: true
        ) == .automatic)
        #expect(ArtworkNavigationStyle.posterFade.resolved(
            reduceMotion: false, hasSource: false, crossFadeSupported: false
        ) == .posterFade)
        #expect(!ArtworkNavigationStyle.posterFade.allowsArtworkSlide(reduceMotion: false))
    }
}
