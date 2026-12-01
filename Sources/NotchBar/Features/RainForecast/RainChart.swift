import SwiftUI

/// The next 24 hours of rain as a blue line on a dark strip.
///
/// Hours run along the top with a tick for each, labelled every three hours. The line rests
/// on the bottom while it's dry and rises with the rain in mm/h. A dashed white line marks
/// now, with a red line beside it. Hover to read an hour's exact amount.
struct RainChart: View {
    let forecast: PrecipitationForecast?
    /// Where the bar has been dragged to. Nil leaves it on the current time.
    var scrubbed: Binding<Date?> = .constant(nil)
    @State private var hoverX: CGFloat?

    static let chartBackground = Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255)
    static let rainBlue = Color(red: 0.24, green: 0.56, blue: 1)

    private let side: CGFloat = 12
    private let labelBand: CGFloat = 15
    private let tickLength: CGFloat = 4
    private let bottomInset: CGFloat = 8

    var body: some View {
        TimelineView(.everyMinute) { context in
            Canvas { canvas, size in
                draw(in: &canvas, size: size, now: context.date)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.chartBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.06)))
        .overlay {
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2).onChanged { drag in scrub(to: drag.location.x, width: geometry.size.width) })
                    .onTapGesture(count: 2) { scrubbed.wrappedValue = nil }
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hoverX = point.x
            case .ended: hoverX = nil
            }
        }
    }

    /// Moves the bar so its red line sits under the pointer.
    private func scrub(to pointerX: CGFloat, width: CGFloat) {
        guard let forecast, !forecast.samples.isEmpty else { return }
        let fraction = min(max(Double((pointerX - 3 - side) / (width - 2 * side)), 0), 1)
        scrubbed.wrappedValue = forecast.start.addingTimeInterval(fraction * forecast.end.timeIntervalSince(forecast.start))
    }

    // MARK: Drawing

    private func draw(in canvas: inout GraphicsContext, size: CGSize, now: Date) {
        guard let forecast, !forecast.samples.isEmpty else {
            let text = canvas.resolve(Text(forecast == nil ? "Loading the forecast…" : "No forecast")
                .font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.45)))
            canvas.draw(text, at: CGPoint(x: size.width / 2, y: size.height / 2))
            return
        }
        let start = forecast.start, span = forecast.end.timeIntervalSince(start)
        let width = size.width - 2 * side
        func x(_ date: Date) -> CGFloat { side + CGFloat(date.timeIntervalSince(start) / span) * width }
        let top = labelBand + tickLength + 6
        let baseline = size.height - bottomInset
        let scale = max(1.0, forecast.peak * 1.2)
        func y(_ mm: Double) -> CGFloat { baseline - CGFloat(min(mm, scale) / scale) * (baseline - top) }

        drawHours(in: &canvas, forecast: forecast, x: x, height: size.height)

        // Baseline, so a dry day still reads as a chart.
        var base = Path()
        base.move(to: CGPoint(x: side, y: baseline))
        base.addLine(to: CGPoint(x: size.width - side, y: baseline))
        canvas.stroke(base, with: .color(.white.opacity(0.12)), lineWidth: 1)

        // The line passes through the middle of each hour and runs flat to both ends.
        var points = forecast.samples.map { CGPoint(x: x($0.start.addingTimeInterval(1800)), y: y($0.mmPerHour)) }
        points.insert(CGPoint(x: side, y: points[0].y), at: 0)
        points.append(CGPoint(x: size.width - side, y: points[points.count - 1].y))
        let line = smoothPath(points)
        var fill = line
        fill.addLine(to: CGPoint(x: size.width - side, y: baseline))
        fill.addLine(to: CGPoint(x: side, y: baseline))
        fill.closeSubpath()
        canvas.fill(fill, with: .linearGradient(Gradient(colors: [Self.rainBlue.opacity(0.28), Self.rainBlue.opacity(0.02)]),
                                                 startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: baseline)))
        canvas.stroke(line, with: .color(Self.rainBlue), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

        // Scale, top right.
        let scaleText = canvas.resolve(Text("\(PrecipitationForecast.format(scale)) mm/h")
            .font(.system(size: 8.5, weight: .medium).monospacedDigit()).foregroundColor(.white.opacity(0.3)))
        canvas.draw(scaleText, at: CGPoint(x: size.width - side - 2, y: top), anchor: .topTrailing)

        drawNow(in: &canvas, x: x(min(max(scrubbed.wrappedValue ?? now, start), forecast.end)), top: labelBand + tickLength, baseline: baseline)
        if let hoverX, scrubbed.wrappedValue == nil { drawInspection(in: &canvas, forecast: forecast, hoverX: hoverX, x: x, y: y, size: size, top: top, baseline: baseline) }
    }

    private func drawHours(in canvas: inout GraphicsContext, forecast: PrecipitationForecast, x: (Date) -> CGFloat, height: CGFloat) {
        var ticks = Path()
        for (index, sample) in forecast.samples.enumerated() {
            let tx = x(sample.start)
            ticks.move(to: CGPoint(x: tx, y: labelBand))
            ticks.addLine(to: CGPoint(x: tx, y: labelBand + tickLength))
            guard index % 3 == 0 else { continue }
            let label = canvas.resolve(Text(forecast.hour(sample.start))
                .font(.system(size: 9, weight: .medium).monospacedDigit()).foregroundColor(.white.opacity(0.5)))
            canvas.draw(label, at: CGPoint(x: max(tx, side + 13), y: labelBand - 2), anchor: .bottom)
        }
        canvas.stroke(ticks, with: .color(.white.opacity(0.22)), lineWidth: 1)
        // Faint hour guides through the plot.
        var guides = Path()
        for (index, sample) in forecast.samples.enumerated() where index > 0 && index % 3 == 0 {
            guides.move(to: CGPoint(x: x(sample.start), y: labelBand + tickLength + 2))
            guides.addLine(to: CGPoint(x: x(sample.start), y: height - bottomInset))
        }
        canvas.stroke(guides, with: .color(.white.opacity(0.04)), lineWidth: 1)
    }

    private func drawNow(in canvas: inout GraphicsContext, x nowX: CGFloat, top: CGFloat, baseline: CGFloat) {
        var dashed = Path()
        dashed.move(to: CGPoint(x: nowX, y: top))
        dashed.addLine(to: CGPoint(x: nowX, y: baseline))
        canvas.stroke(dashed, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        var red = Path()
        red.move(to: CGPoint(x: nowX + 3, y: top))
        red.addLine(to: CGPoint(x: nowX + 3, y: baseline))
        canvas.stroke(red, with: .color(Color(red: 1, green: 0.23, blue: 0.19)), lineWidth: 1.5)
        let label = canvas.resolve(Text("Now").font(.system(size: 9, weight: .semibold)).foregroundColor(.white))
        canvas.draw(label, at: CGPoint(x: nowX + 7, y: baseline - 3), anchor: .bottomLeading)
    }

    private func drawInspection(in canvas: inout GraphicsContext, forecast: PrecipitationForecast, hoverX: CGFloat,
                                x: (Date) -> CGFloat, y: (Double) -> CGFloat, size: CGSize, top: CGFloat, baseline: CGFloat) {
        let fraction = Double((hoverX - side) / (size.width - 2 * side))
        let date = forecast.start.addingTimeInterval(min(max(fraction, 0), 0.9999) * forecast.end.timeIntervalSince(forecast.start))
        guard let sample = forecast.sample(at: date) else { return }
        let mx = x(sample.start.addingTimeInterval(1800))
        let point = CGPoint(x: mx, y: y(sample.mmPerHour))

        var guide = Path()
        guide.move(to: CGPoint(x: mx, y: top - 4))
        guide.addLine(to: CGPoint(x: mx, y: baseline))
        canvas.stroke(guide, with: .color(.white.opacity(0.25)), lineWidth: 1)
        canvas.fill(Path(ellipseIn: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)), with: .color(Self.rainBlue))
        canvas.stroke(Path(ellipseIn: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)), with: .color(.white), lineWidth: 1.2)

        let text = canvas.resolve(Text("\(forecast.hour(sample.start))–\(forecast.hour(sample.end))  ")
            .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundColor(.white.opacity(0.7))
            + Text("\(String(format: "%.2f", sample.mmPerHour)) mm/h")
            .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(.white))
        let textSize = text.measure(in: size)
        let box = CGSize(width: textSize.width + 14, height: textSize.height + 6)
        let boxX = min(max(mx - box.width / 2, 4), size.width - box.width - 4)
        let boxY = max(top, min(point.y - box.height - 8, baseline - box.height - 4))
        let rect = CGRect(origin: CGPoint(x: boxX, y: boxY), size: box)
        canvas.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(Color(white: 0.2)))
        canvas.draw(text, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    /// Curves between points with flat tangents, so the line never dips below zero or
    /// overshoots a peak.
    private func smoothPath(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for (a, b) in zip(points, points.dropFirst()) {
            let midX = (a.x + b.x) / 2
            path.addCurve(to: b, control1: CGPoint(x: midX, y: a.y), control2: CGPoint(x: midX, y: b.y))
        }
        return path
    }
}
