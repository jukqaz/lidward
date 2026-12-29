import AppKit

enum Sound {
    private static var playing: NSSound?

    static func play(_ cue: Cue) {
        guard let url = Bundle.main.url(forResource: cue.rawValue, withExtension: "m4a"),
            let sound = NSSound(contentsOf: url, byReference: true)
        else { return }
        playing?.stop()
        sound.volume = 0.5
        playing = sound
        sound.play()
    }
}
