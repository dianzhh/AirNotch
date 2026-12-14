import AppKit
import SwiftUI
import QuartzCore

/// Off-CPU CoreAnimation 4-bar audio visualizer.
/// Animates CAShapeLayer sublayers directly in macOS WindowServer GPU compositor (24fps)
/// WITHOUT invalidating SwiftUI's parent NotchShape render tree -> ~0.0% AirNotch CPU even while playing!
struct AudioWaveBarsView: NSViewRepresentable {
    var isPlaying: Bool
    var tintColor: NSColor

    func makeNSView(context: Context) -> AudioWaveNSView {
        let view = AudioWaveNSView(frame: NSRect(x: 0, y: 0, width: 17, height: 14))
        view.update(isPlaying: isPlaying, color: tintColor)
        return view
    }

    func updateNSView(_ nsView: AudioWaveNSView, context: Context) {
        nsView.update(isPlaying: isPlaying, color: tintColor)
    }
}

final class AudioWaveNSView: NSView {
    private var barLayers: [CAShapeLayer] = []
    private var currentPlaying: Bool?
    private let barCount = 4
    private let barWidth: CGFloat = 2.4
    private let barSpacing: CGFloat = 2.2
    private let maxBarHeight: CGFloat = 14.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        setupBars()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let totalW = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
        return NSSize(width: totalW, height: maxBarHeight)
    }

    private func setupBars() {
        let totalW = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
        for i in 0..<barCount {
            let x = CGFloat(i) * (barWidth + barSpacing)
            let bar = CAShapeLayer()
            bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: maxBarHeight)
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.position = CGPoint(x: x + barWidth / 2.0, y: maxBarHeight / 2.0)
            bar.path = CGPath(
                roundedRect: CGRect(x: 0, y: 0, width: barWidth, height: maxBarHeight),
                cornerWidth: barWidth / 2.0,
                cornerHeight: barWidth / 2.0,
                transform: nil
            )
            bar.fillColor = NSColor.white.cgColor
            bar.transform = CATransform3DMakeScale(1.0, 0.28, 1.0)
            layer?.addSublayer(bar)
            barLayers.append(bar)
        }
        frame.size = NSSize(width: totalW, height: maxBarHeight)
    }

    override func layout() {
        super.layout()
        let totalW = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
        let startX = max(0, (bounds.width - totalW) / 2.0)
        let midY = bounds.height / 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in barLayers.enumerated() {
            let x = startX + CGFloat(i) * (barWidth + barSpacing) + barWidth / 2.0
            bar.position = CGPoint(x: x, y: midY)
        }
        CATransaction.commit()
    }

    func update(isPlaying: Bool, color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cgColor = color.cgColor
        for bar in barLayers {
            bar.fillColor = cgColor
        }
        CATransaction.commit()

        let hasActiveAnim = barLayers.first?.animation(forKey: "waveScale") != nil
        if currentPlaying == isPlaying && (isPlaying == hasActiveAnim) {
            return
        }
        currentPlaying = isPlaying

        if isPlaying {
            startGPUWaveAnimations()
        } else {
            stopGPUWaveAnimations()
        }
    }

    private func startGPUWaveAnimations() {
        let profiles: [([NSNumber], CFTimeInterval, CGFloat)] = [
            ([0.28, 0.86, 0.36, 0.66, 0.28], 0.88, 0.55),
            ([0.45, 0.26, 1.00, 0.46, 0.45], 1.05, 0.88),
            ([0.30, 0.75, 0.32, 0.92, 0.30], 0.79, 0.42),
            ([0.52, 0.28, 0.82, 0.35, 0.52], 0.97, 0.70)
        ]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in barLayers.enumerated() {
            bar.removeAnimation(forKey: "waveScale")
            let (vals, dur, modelScale) = profiles[i % profiles.count]
            bar.transform = CATransform3DMakeScale(1.0, modelScale, 1.0)
            let anim = CAKeyframeAnimation(keyPath: "transform.scale.y")
            anim.values = vals
            anim.keyTimes = [0.0, 0.25, 0.52, 0.78, 1.0]
            anim.calculationMode = .cubic
            anim.duration = dur
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            if #available(macOS 13.0, *) {
                anim.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 24, preferred: 24)
            }
            bar.add(anim, forKey: "waveScale")
        }
        CATransaction.commit()
    }

    private func stopGPUWaveAnimations() {
        let restHeights: [CGFloat] = [0.24, 0.32, 0.24, 0.28]
        for (i, bar) in barLayers.enumerated() {
            let currentScale = (bar.presentation()?.value(forKeyPath: "transform.scale.y") as? CGFloat) ?? 0.3
            bar.removeAnimation(forKey: "waveScale")
            let target = restHeights[i % restHeights.count]
            let settle = CABasicAnimation(keyPath: "transform.scale.y")
            settle.fromValue = currentScale
            settle.toValue = target
            settle.duration = 0.22
            settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bar.transform = CATransform3DMakeScale(1.0, target, 1.0)
            bar.add(settle, forKey: "settleScale")
        }
    }
}

extension NSImage {
    /// Extracts a vibrant accent color from album cover artwork once on track change using 12-hue-bucket vibrancy weighting.
    func dominantVibrantColor() -> NSColor {
        let sampleSize = 24
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: sampleSize,
            pixelsHigh: sampleSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: sampleSize * 4,
            bitsPerPixel: 32
        ) else {
            return NSColor(calibratedRed: 0.35, green: 0.86, blue: 1.0, alpha: 1.0)
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        self.draw(
            in: NSRect(x: 0, y: 0, width: sampleSize, height: sampleSize),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        guard let ptr = rep.bitmapData else {
            return .white
        }

        let bucketCount = 12
        var bucketWeight = [CGFloat](repeating: 0, count: bucketCount)
        var bucketR = [CGFloat](repeating: 0, count: bucketCount)
        var bucketG = [CGFloat](repeating: 0, count: bucketCount)
        var bucketB = [CGFloat](repeating: 0, count: bucketCount)
        var totalVibrantWeight: CGFloat = 0

        var fallbackR: CGFloat = 0
        var fallbackG: CGFloat = 0
        var fallbackB: CGFloat = 0
        var fallbackWeight: CGFloat = 0

        for i in 0..<(sampleSize * sampleSize) {
            let offset = i * 4
            let r = CGFloat(ptr[offset]) / 255.0
            let g = CGFloat(ptr[offset + 1]) / 255.0
            let b = CGFloat(ptr[offset + 2]) / 255.0

            let c = NSColor(deviceRed: r, green: g, blue: b, alpha: 1.0)
            let sat = c.saturationComponent
            let bri = c.brightnessComponent

            if sat >= 0.20 && bri >= 0.16 {
                let w = sat * sat * (0.35 + bri * 0.65)
                let idx = min(bucketCount - 1, max(0, Int(c.hueComponent * CGFloat(bucketCount))))
                bucketWeight[idx] += w
                bucketR[idx] += r * w
                bucketG[idx] += g * w
                bucketB[idx] += b * w
                totalVibrantWeight += w
            }

            let fw: CGFloat = (bri > 0.12 && bri < 0.94) ? (0.15 + sat * 2.5) : 0.04
            fallbackR += r * fw
            fallbackG += g * fw
            fallbackB += b * fw
            fallbackWeight += fw
        }

        if totalVibrantWeight > 0.45,
           let bestIdx = bucketWeight.indices.max(by: { bucketWeight[$0] < bucketWeight[$1] }),
           bucketWeight[bestIdx] > 0.05 {
            let w = bucketWeight[bestIdx]
            let picked = NSColor(deviceRed: bucketR[bestIdx] / w, green: bucketG[bestIdx] / w, blue: bucketB[bestIdx] / w, alpha: 1.0)
            return NSColor(
                calibratedHue: picked.hueComponent,
                saturation: min(0.95, max(0.58, picked.saturationComponent * 1.15)),
                brightness: min(1.0, max(0.86, picked.brightnessComponent * 1.25)),
                alpha: 1.0
            )
        }

        guard fallbackWeight > 0.01 else { return .white }
        let avg = NSColor(deviceRed: fallbackR / fallbackWeight, green: fallbackG / fallbackWeight, blue: fallbackB / fallbackWeight, alpha: 1.0)
        if avg.saturationComponent < 0.12 {
            return NSColor(calibratedWhite: 0.92, alpha: 1.0)
        }
        return NSColor(
            calibratedHue: avg.hueComponent,
            saturation: min(0.95, max(0.55, avg.saturationComponent * 1.25)),
            brightness: min(1.0, max(0.85, avg.brightnessComponent * 1.2)),
            alpha: 1.0
        )
    }
}
