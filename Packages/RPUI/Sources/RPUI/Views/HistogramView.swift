#if os(macOS)

    import RPCore
    import RPEngine
    import SwiftUI

    /// The RGB histogram at the top of the right panel, where Lightroom has it,
    /// over the numbers the photo was shot with (docs/ADR-0024, 0041).
    ///
    /// ## What it draws
    ///
    /// The Lightroom convention, unchanged because it is the one a working
    /// photographer already reads: three overlapping translucent channel
    /// distributions, 256 bins, R / G / B in their own hues at low opacity so the
    /// overlaps blend lighter — grey where all three agree, yellow where red and
    /// green do, and so on. The luma distribution is in the reading too
    /// (`ImageHistogram.Channel.luma`) and is drawn as a faint outline behind the
    /// three, because it is free and it is what tells a blown highlight from a
    /// saturated one.
    ///
    /// All three are scaled by ``RPEngine/ImageHistogram/rgbPeak`` — one divisor
    /// for the three, so their relative heights are real — and the curve is drawn
    /// with a **square-root** vertical scale. That is not decoration: a linear
    /// scale on a normal portrait is one spike in the midtones and a flat line
    /// everywhere else, which hides exactly the shadow and highlight detail the
    /// plot exists to show. Every photo application does the same thing.
    ///
    /// ## The zones
    ///
    /// Marked off and named under the plot, one per light slider (``Zone``). Under the
    /// pointer a zone lights up and the line below names its slider and the value it is at.
    ///
    /// ## What it is not
    ///
    /// Not a control: no click-to-set-black-point, no channel toggles, no
    /// clipping badges. It reports. `ImageHistogram.clippedHighlightFraction`
    /// exists for the day a clipping indicator is asked for.
    struct HistogramView: View {
        let controller: HistogramController
        let shot: Shot?
        /// The canvas shows the untouched photo, which this is not a plot of.
        var isStale = false
        /// Where a light slider stands, by its key.
        var sliderValue: (String) -> Double = { _ in 0 }

        @State private var hovered: Zone?
        @State private var plotWidth: CGFloat = 1

        /// The part of the plot each light slider moves most. A guide, not a border: the
        /// sliders run into each other (docs/ADR-0024).
        enum Zone: CaseIterable {
            case blacks, shadows, exposure, highlights, whites

            var range: ClosedRange<Double> {
                switch self {
                case .blacks: 0...0.1
                case .shadows: 0.1...0.3
                case .exposure: 0.3...0.7
                case .highlights: 0.7...0.9
                case .whites: 0.9...1
                }
            }

            var width: Double { range.upperBound - range.lowerBound }

            /// Short enough for the narrowest one.
            var name: String {
                switch self {
                case .blacks: "Blacks"
                case .shadows: "Shadows"
                case .exposure: "Midtones"
                case .highlights: "Highlights"
                case .whites: "Whites"
                }
            }

            var sliderKey: String {
                switch self {
                case .blacks: ColorSliders.Key.blacks
                case .shadows: ColorSliders.Key.shadows
                case .exposure: ColorSliders.Key.exposure
                case .highlights: ColorSliders.Key.highlights
                case .whites: ColorSliders.Key.whites
                }
            }

            /// As the panel names it.
            var sliderLabel: String {
                SliderPanelLayout.section(forKey: EditState.SectionKey.color)?
                    .parameters.first { $0.key == sliderKey }?.label ?? name
            }

            static func at(_ fraction: Double) -> Zone {
                allCases.first { fraction < $0.range.upperBound } ?? .whites
            }
        }

        static let plotHeight: CGFloat = 92

        var body: some View {
            VStack(spacing: 4) {
                Canvas { context, size in
                    if let hovered {
                        context.fill(
                            Path(
                                CGRect(
                                    x: size.width * hovered.range.lowerBound, y: 0,
                                    width: size.width * hovered.width, height: size.height)),
                            with: .color(.white.opacity(0.08)))
                    }
                    if controller.hasReading {
                        Self.draw(controller.histogram, in: &context, size: size)
                    }
                    var borders = Path()
                    for zone in Zone.allCases.dropLast() {
                        let x = size.width * zone.range.upperBound
                        borders.move(to: CGPoint(x: x, y: 0))
                        borders.addLine(to: CGPoint(x: x, y: size.height))
                    }
                    context.stroke(
                        borders, with: .color(.white.opacity(0.28)),
                        style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }
                .frame(height: Self.plotHeight)
                .frame(maxWidth: .infinity)
                .background(Color(hex: 0x0D0D0D))
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(RPTheme.hairlineStrong, lineWidth: 1)
                }
                .onDarkPlate()
                .opacity(isStale ? 0.35 : 1)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { plotWidth = $0 }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hovered = .at(point.x / max(plotWidth, 1))
                    case .ended: hovered = nil
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Biểu đồ màu")
                .accessibilityValue(Self.accessibilityValue(of: controller.histogram))

                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        ForEach(Zone.allCases, id: \.self) { zone in
                            Text(zone.name)
                                .foregroundStyle(
                                    hovered == zone ? RPTheme.textPrimary : RPTheme.textMuted)
                                .fixedSize()
                                .frame(width: geometry.size.width * zone.width)
                        }
                    }
                }
                .font(RPTheme.text(9))
                .frame(height: 11)
                .accessibilityHidden(true)

                HStack {
                    if let hovered {
                        Text(hovered.sliderLabel)
                        Spacer(minLength: 4)
                        Text(
                            SliderValueEntry(unit: .amount, range: -100...100)
                                .displayText(for: sliderValue(hovered.sliderKey)))
                    } else {
                        ForEach(Array(Self.exposure(of: shot).enumerated()), id: \.offset) {
                            index, text in
                            if index > 0 { Spacer(minLength: 4) }
                            Text(text)
                        }
                    }
                }
                .font(RPTheme.mono(10.5))
                .foregroundStyle(hovered == nil ? RPTheme.textTertiary : RPTheme.textPrimary)
                .frame(height: 13)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(RPTheme.chrome)
        }

        /// ISO, focal length, aperture, shutter; nothing for what the file does
        /// not say.
        static func exposure(of shot: Shot?) -> [String] {
            guard let shot else { return [] }
            var texts: [String] = []
            if shot.capture.iso != nil { texts.append("ISO " + ShotDisplay.iso(shot)) }
            if let focal = shot.capture.focalLengthMillimetres, focal > 0 {
                texts.append("\(Int(focal.rounded())) mm")
            }
            if shot.capture.aperture != nil { texts.append(ShotDisplay.aperture(shot)) }
            if shot.capture.shutterSpeedSeconds != nil {
                let shutter = ShotDisplay.shutter(shot)
                texts.append(shutter.hasSuffix("s") ? shutter : shutter + " s")
            }
            return texts
        }

        // MARK: - Drawing

        private static func draw(
            _ histogram: ImageHistogram, in context: inout GraphicsContext, size: CGSize
        ) {
            // Luma first and faint: it sits *behind* the three colour curves, so
            // an eye looking for a channel is never reading the grey one by
            // mistake.
            let luma = Self.path(
                of: histogram.normalised(.luma), in: size,
                // Luma is normalised against the RGB peak too, and on a neutral
                // frame that makes it roughly three times taller than any one
                // channel. Scale it back so it stays a backdrop.
                scale: 1.0 / 3.0)
            context.fill(luma, with: .color(.white.opacity(0.10)))

            for (channel, colour) in Self.channels {
                let path = Self.path(of: histogram.normalised(channel), in: size, scale: 1)
                // `.plusLighter` is what makes the overlaps read the way every
                // photo application's histogram does: red over green shows
                // yellow, all three show grey-white.
                context.blendMode = .plusLighter
                context.fill(path, with: .color(colour.opacity(0.36)))
                context.blendMode = .normal
                context.stroke(path, with: .color(colour.opacity(0.85)), lineWidth: 0.75)
            }
        }

        static let channels: [(ImageHistogram.Channel, Color)] = [
            (.red, Color(red: 1, green: 0.25, blue: 0.25)),
            (.green, Color(red: 0.30, green: 1, blue: 0.40)),
            (.blue, Color(red: 0.36, green: 0.55, blue: 1)),
        ]

        /// The filled area under one channel's curve, in view coordinates.
        ///
        /// `sqrt` on the height, for the reason in the type's doc comment. Pure
        /// and `static` so `HistogramViewTests` can assert on the geometry
        /// without rendering anything.
        static func path(of bins: [Double], in size: CGSize, scale: Double) -> Path {
            var path = Path()
            guard !bins.isEmpty, size.width > 0, size.height > 0 else { return path }
            let step = size.width / CGFloat(bins.count - 1)
            path.move(to: CGPoint(x: 0, y: size.height))
            for (index, value) in bins.enumerated() {
                let height = (min(max(value, 0), 1) * scale).squareRoot()
                path.addLine(
                    to: CGPoint(
                        x: CGFloat(index) * step,
                        y: size.height - CGFloat(height) * size.height))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
            return path
        }

        /// What VoiceOver reads: the shape of the distribution in words, because
        /// a picture of a curve is not available to it. Pure, so it is tested.
        static func accessibilityValue(of histogram: ImageHistogram) -> String {
            guard histogram.sampleCount > 0 else { return "Chưa có dữ liệu" }
            let clipped = histogram.clippedHighlightFraction
            let percent = Int((clipped * 100).rounded())
            guard percent >= 1 else { return "Không có vùng cháy sáng" }
            return "\(percent)% điểm ảnh cháy sáng"
        }
    }

#endif
