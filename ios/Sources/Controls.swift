import SwiftUI

/// Colours and type: pale paper-blue console, black line drawing, mono type.
enum T {
    static let bg = Color(red: 0.796, green: 0.867, blue: 0.894)
    static let ink = Color(red: 0.078, green: 0.078, blue: 0.078)
    static let dim = Color(red: 0.306, green: 0.353, blue: 0.376)
    static let soft = Color(red: 0.616, green: 0.702, blue: 0.737)
    static let hl = Color(red: 0.722, green: 0.808, blue: 0.843)
    static let rec = Color(red: 0.784, green: 0.259, blue: 0.227)
    static let solo = Color(red: 0.169, green: 0.310, blue: 0.780)
    static let meter = Color(red: 0.369, green: 0.624, blue: 0.357)
    static let hot = Color(red: 0.851, green: 0.569, blue: 0.169)
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Square outlined button; filled when on.
struct BoxStyle: ButtonStyle {
    var on = false
    var fill: Color = T.ink
    var onText: Color = T.bg
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(T.mono(13, .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundColor(on ? onText : T.ink)
            .background(on ? fill : T.bg)
            .overlay(Rectangle().stroke(on ? fill : T.ink, lineWidth: 1.5))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// Round knob: drag up or down, double-tap to reset.
struct Knob: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let def: Double
    var size: CGFloat = 46
    @State private var start: Double? = nil

    var body: some View {
        let span = range.upperBound - range.lowerBound
        let f = (value - range.lowerBound) / span
        let fz = (def - range.lowerBound) / span
        ZStack {
            Circle().stroke(T.ink, lineWidth: 1.5).padding(size * 0.09)
            ArcShape(from: -135 + 270 * min(f, fz), to: -135 + 270 * max(f, fz)).stroke(T.ink, lineWidth: 1.5)
            Rectangle().fill(T.ink)
                .frame(width: 1.7, height: size * 0.28)
                .offset(y: -size * 0.2)
                .rotationEffect(.degrees(-135 + 270 * f))
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 1)
            .onChanged { g in
                if start == nil { start = value }
                let v = (start ?? value) - Double(g.translation.height) / 170 * span
                value = min(range.upperBound, max(range.lowerBound, v))
            }
            .onEnded { _ in start = nil })
        .simultaneousGesture(TapGesture(count: 2).onEnded { value = def })
    }
}

struct ArcShape: Shape {
    var from: Double
    var to: Double
    func path(in r: CGRect) -> Path {
        var p = Path()
        guard to - from > 2 else { return p }
        p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: r.width / 2 - 0.75,
                 startAngle: .degrees(from - 90), endAngle: .degrees(to - 90), clockwise: false)
        return p
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Vertical fader: a line with a square cap. Double-tap for 0 dB.
struct Fader: View {
    @Binding var value: Double
    @State private var start: Double? = nil

    var body: some View {
        GeometryReader { g in
            let pad: CGFloat = 18
            let h = max(1, g.size.height - pad * 2)
            let y = pad + CGFloat(1 - value) * h
            let zy = pad + CGFloat(1 - Fx.zeroDb) * h
            ZStack(alignment: .top) {
                Rectangle().fill(T.ink).frame(width: 1.5).padding(.vertical, pad)
                Rectangle().fill(T.ink).frame(width: 10, height: 1.5).offset(y: zy)
                Rectangle().fill(T.bg)
                    .overlay(Rectangle().stroke(T.ink, lineWidth: 1.5))
                    .frame(height: 18)
                    .offset(y: y - 9)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .top)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { d in
                    if start == nil { start = value }
                    value = min(1, max(0, (start ?? value) - Double(d.translation.height / h)))
                }
                .onEnded { _ in start = nil })
            .simultaneousGesture(TapGesture(count: 2).onEnded { value = Fx.zeroDb })
        }
    }
}

/// Level meter: green, amber near the top.
struct MeterView: View {
    @EnvironmentObject var store: Store
    let i: Int
    var body: some View {
        TimelineView(.animation) { _ in
            let pk = Double(store.level(i))
            let db = pk > 0 ? 20 * log10(pk) : -60
            let f = min(1, max(0, (db + 60) / 60))
            GeometryReader { g in
                Rectangle().fill(db > -3 ? T.hot : T.meter)
                    .frame(height: g.size.height * CGFloat(f))
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .overlay(Rectangle().stroke(T.ink, lineWidth: 1.5))
        }
    }
}

/// A row of square choices.
struct Seg<V: Hashable>: View {
    let values: [V]
    let label: (V) -> String
    @Binding var selection: V
    var body: some View {
        HStack(spacing: 6) {
            ForEach(values, id: \.self) { v in
                Button(label(v)) { selection = v }
                    .buttonStyle(BoxStyle(on: v == selection))
                    .frame(minWidth: 46, maxWidth: 64)
                    .frame(height: 38)
            }
        }
    }
}

/// A labelled row inside a panel.
struct Row<Content: View>: View {
    let label: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(T.mono(13))
            Spacer(minLength: 6)
            content()
        }
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(T.soft).frame(height: 1) }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
