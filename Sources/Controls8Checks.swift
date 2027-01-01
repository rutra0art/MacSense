import CoreAudio
import Foundation

@MainActor func verifyControls8(_ h: Hub, _ temp: URL, _ expect: (Bool, String) -> Void) async {
    guard testing else { return }
    let apps = Mixer8App.group([
        9: "/Applications/Example.app/Contents/MacOS/Example",
        4: "/Applications/Example.app/Contents/Frameworks/Child.app/Contents/MacOS/Child",
        8: "/usr/bin/no-app",
        0: "/Applications/Skipped.app/Contents/MacOS/Skipped",
        15: "Invalid.app/MacOS",
    ])
    expect(
        apps.count == 1 && apps.first?.name == "Example" && apps.first?.processes == [4, 9],
        "audio tap groups helpers by outer application, never unknown processes")

    // Synthetic two-channel PCM only. No live Core Audio, status bar or permission calls.
    let signal = Mixer8Signal()
    let wave: [Float] = [1, -1, 0.5, -0.5]
    func render(channels: UInt32 = 2) -> [Float] {
        var input = wave, output = [Float](repeating: 1, count: wave.count)
        input.withUnsafeMutableBytes { first in
            output.withUnsafeMutableBytes { second in
                var source = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: channels, mDataByteSize: UInt32(first.count), mData: first.baseAddress))
                var target = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2, mDataByteSize: UInt32(second.count), mData: second.baseAddress))
                signal.render(&source, &target)
            }
        }
        return output
    }
    expect(render() == wave && signal.audible.load(ordering: .relaxed), "preserve unity stereo playback")
    signal.set(50)
    expect(
        render() == [0.75, -0.75, 0.25, -0.25] && render() == [0.5, -0.5, 0.25, -0.25],
        "ramp across stereo frames then hold half volume")
    signal.set(-5)
    _ = render()
    expect(render().allSatisfy { $0 == 0 }, "negative volume clamped to mute")
    signal.set(140)
    _ = render()
    expect(render() == wave, "no amplification past original signal")
    expect(
        render(channels: 1).allSatisfy { $0 == 0 } && signal.invalid.load(ordering: .relaxed),
        "unexpected input stops mixing without leaking a different channel")

    var layout = Divider8Layout()
    layout.toggle()
    expect(!layout.expanded, "disabled separator cannot take up space")
    layout.enabled = true
    layout.width = Divider8Layout.suggestedWidth(screen: 1512, rightArea: 660, markerEdge: 1380)
    layout.toggle()
    expect(layout.length == 480, "bounded separator fits notch and leaves room for overflow")
    layout.toggle()
    expect(layout.length == Divider8Layout.openWidth, "reveal restores compact separator")
    expect(
        !h.controls8.busy && !h.controls8.layout.enabled && h.controls8.levels.isEmpty,
        "controls opt in, no devices or icons on launch")
}
