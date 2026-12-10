import AppKit
import ImageIO
import QuartzCore
import SwiftUI

struct StickerArtwork<Loading: View, Failure: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var artwork: StickerImageSequence?
    @State private var failed = false
    let url: URL
    let pixelSize: Int
    @ViewBuilder let loading: () -> Loading
    @ViewBuilder let failure: () -> Failure

    var body: some View {
        Group {
            if let artwork {
                StickerAnimationView(artwork: artwork, playing: !reduceMotion && activeState != .inactive)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if failed {
                failure()
            } else {
                loading()
            }
        }
        .task(id: url) {
            artwork = nil
            failed = false
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw URLError(.badServerResponse)
                }
                let size = pixelSize
                let decode = Task.detached(priority: .utility) {
                    StickerImageSequence.decode(data, pixelSize: size)
                }
                let image = await withTaskCancellationHandler {
                    await decode.value
                } onCancel: {
                    decode.cancel()
                }
                try Task.checkCancellation()
                artwork = image
                failed = image == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

struct StickerImageSequence: Sendable {
    let id = UUID()
    let frames: [CGImage]
    let startTimes: [TimeInterval]
    let duration: TimeInterval
    let loopCount: Int

    static func decode(_ data: Data, pixelSize: Int) -> Self? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        // Limit decoded pixels and sample unusually long sequences without changing their duration.
        let step = max(1, (count - 1) / 360 + 1)
        let frameCount = (count - 1) / step + 1
        let budgetedSize = Int(sqrt(4_000_000 / Double(frameCount)))
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(pixelSize, budgetedSize))
        ] as CFDictionary
        var frames: [CGImage] = []
        var startTimes: [TimeInterval] = []
        var duration: TimeInterval = 0
        for index in 0..<count {
            guard !Task.isCancelled else { return nil }
            if index.isMultiple(of: step), let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options) {
                frames.append(frame)
                startTimes.append(duration)
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil).map { $0 as NSDictionary }
            duration += frameDelay(properties)
        }
        guard !frames.isEmpty else { return nil }
        startTimes[0] = 0
        let properties = CGImageSourceCopyProperties(source, nil).map { $0 as NSDictionary }
        let loopCount = formatProperties(properties)?["LoopCount"] as? Int ?? 1
        return Self(frames: frames, startTimes: startTimes, duration: duration, loopCount: max(0, loopCount))
    }

    private static func formatProperties(_ properties: NSDictionary?) -> NSDictionary? {
        (properties?[kCGImagePropertyGIFDictionary] ?? properties?[kCGImagePropertyWebPDictionary]
            ?? properties?[kCGImagePropertyPNGDictionary]) as? NSDictionary
    }

    private static func frameDelay(_ properties: NSDictionary?) -> TimeInterval {
        let format = formatProperties(properties)
        let delay = (format?["UnclampedDelayTime"] as? Double) ?? (format?["DelayTime"] as? Double) ?? 0.1
        return delay.isFinite && delay >= 0.02 ? delay : 0.1
    }
}

private struct StickerAnimationView: NSViewRepresentable {
    let artwork: StickerImageSequence
    let playing: Bool

    func makeNSView(context: Context) -> Canvas {
        let view = Canvas()
        view.wantsLayer = true
        view.layer?.contentsGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: Canvas, context: Context) {
        guard let layer = view.layer, view.artworkID != artwork.id || view.playing != playing else { return }
        view.artworkID = artwork.id
        view.playing = playing
        layer.removeAnimation(forKey: "sticker")
        layer.contents = artwork.frames[0]
        guard playing, artwork.frames.count > 1 else { return }

        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.calculationMode = .discrete
        animation.values = artwork.frames + [artwork.frames[artwork.frames.count - 1]]
        animation.keyTimes = artwork.startTimes.map { NSNumber(value: $0 / artwork.duration) } + [1]
        animation.duration = artwork.duration
        animation.repeatCount = artwork.loopCount == 0 ? .greatestFiniteMagnitude : Float(artwork.loopCount)
        animation.isRemovedOnCompletion = false
        animation.fillMode = .forwards
        layer.add(animation, forKey: "sticker")
    }

    final class Canvas: NSView {
        var artworkID: UUID?
        var playing = false
    }
}
