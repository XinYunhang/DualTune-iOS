import SwiftUI

extension CrateRecord {
    var stock: CrateInk { CrateInk.stock[Int((seed >> 8) % 5)] }
    var number: String {
        (platform == .netease ? "NCM-" : "QQ-") + String(format: "%03d", Int(seed % 1000))
    }
}

/// The shelf and all four edges are printed from the same design.
struct CrateSpine: View {
    let record: CrateRecord
    let ink: CrateInk

    var body: some View {
        HStack(spacing: 9) {
            if record.seed % 5 == 2 { catalogue }
            title
            if record.seed % 5 != 2 { catalogue }
        }
        .foregroundStyle(ink.type)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ink.paper)
        .overlay {
            Canvas { context, size in
                var grain = Path()
                for x in stride(from: -size.height, through: size.width, by: 3.5) {
                    grain.move(to: CGPoint(x: x, y: size.height))
                    grain.addLine(to: CGPoint(x: x + size.height * 0.42, y: 0))
                }
                context.stroke(grain, with: .color(.black.opacity(0.065)), lineWidth: 0.55)
            }
            VStack(spacing: 0) {
                Color.white.opacity(0.19).frame(height: 0.7)
                Spacer()
                Color.black.opacity(0.24).frame(height: 1)
            }
        }
    }

    private var catalogue: some View {
        Text(record.number)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .fixedSize()
    }

    private var title: some View {
        let style = record.seed % 5
        let text = Text(style == 1 || style == 3 ? record.title.uppercased() : record.title)
        return Group {
            switch style {
            case 0: text.font(.system(size: 20, weight: .bold, design: .serif)).tracking(1.5)
            case 1: text.font(.system(size: 21, weight: .black)).fontWidth(.compressed)
            case 2: text.font(.system(size: 16, weight: .semibold)).tracking(1)
            case 3: text.font(.system(size: 15, weight: .heavy, design: .rounded)).fontWidth(.expanded)
            default: text.font(.system(size: 19, weight: .bold, design: .serif)).italic()
            }
        }
        .minimumScaleFactor(0.76)
        .frame(maxWidth: .infinity, alignment: style == 2 ? .trailing : style == 1 ? .leading : .center)
    }

    func impression() -> CGImage? {
        let printer = ImageRenderer(content: self.frame(width: 360, height: 34))
        printer.scale = 2
        return printer.cgImage
    }
}

struct CrateRow: View {
    let record: CrateRecord
    @State private var ink: CrateInk?

    var body: some View {
        CrateSpine(record: record, ink: ink ?? record.stock)
            .frame(height: 44 + CGFloat(record.seed % 8))
            .clipShape(.rect(cornerRadius: 4))
            .task(id: record.cover) {
                ink = nil
                guard let url = record.cover else { return }
                let sampled = await CratePress.shared.ink(for: url)
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.25)) { ink = sampled }
            }
    }
}
