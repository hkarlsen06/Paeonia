import DistortionWavesKit

extension DistortionWaveStyle {
    /// The ring that leaves your avatar on the Us tab once your story is posted.
    static let storyPosted: DistortionWaveStyle = {
        var style = DistortionWaveStyle(type: .center)
        style.palette = .sunset
        // The kit sizes the ring for a 500 pt sheet. This one crosses the whole window, so it
        // takes the full-screen lengths the other types use.
        let screen = DistortionWaveStyle(type: .vertical)
        style.pull = screen.pull
        style.inhale = screen.inhale
        style.amplitude = screen.amplitude
        style.lensWidth = screen.lensWidth
        style.swell = screen.swell
        style.blur = screen.blur
        style.blurAhead = screen.blurAhead
        style.blurBehind = screen.blurBehind
        style.lead = screen.lead
        style.tail = screen.tail
        style.rimSoftness = screen.rimSoftness
        style.particleReach = screen.particleReach
        style.particleFlight = screen.particleFlight
        style.particleGap = screen.particleGap
        // Us shows an old picture until the wave ends. The kit's ring lingers for 4.2 s; these
        // end it in about 2.4 s.
        style.rimFade = 2
        style.hairlineLinger = 0.6
        style.hairlineFade = 1.6
        style.particleLife = 2.1
        return style
    }()
}
