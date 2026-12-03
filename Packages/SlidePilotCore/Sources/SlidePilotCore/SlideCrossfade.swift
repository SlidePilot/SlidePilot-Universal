/// The crossfade between slides on the presentation screen (LAY-07): the new slide fades in
/// over the old one, which stays fully visible until the fade ends.
public enum SlideCrossfade {
    /// The duration, with ease-in-ease-out timing. Short enough for Beamer build steps.
    public static let duration: Double = 0.4

    /// Whether a slide change fades: only when the setting is on and Reduce Motion is off.
    public static func isActive(setting: Bool, reduceMotion: Bool) -> Bool {
        setting && !reduceMotion
    }
}
