import SwiftUI

struct CrateSleeve: View {
    let record: CrateRecord
    let spine: Bool
    @State private var extracted: CrateInk?

    private var ink: CrateInk {
        extracted ?? CrateInk.stock[Int(record.seed % 5)]
    }

    var body: some View {
        Group {
            if spine {
                lettering
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(ink.type)
                    .padding(.horizontal, 15)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(ink.paper)
                    .overlay(ridge)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .shadow(color: .black.opacity(0.42), radius: 1, y: 1)
            } else {
                jacket
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(record.title)，\(record.platform.displayName)，\(record.subtitle)")
        .task(id: record.cover) {
            extracted = nil
            guard let url = record.cover else { return }
            let result = await CratePress.shared.ink(for: url)
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.3)) { extracted = result }
        }
    }

    private var number: some View {
        let prefix = record.platform == .netease ? "NCM" : "QQ"
        return Text(String(format: "%@-%03d", prefix, Int(record.seed % 1000)))
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .fixedSize()
    }

    @ViewBuilder private var lettering: some View {
        let title = Text(record.title)
        switch record.seed % 5 {
        case 0:
            title.font(.system(.headline, design: .serif)).tracking(2)
        case 1:
            HStack {
                title.font(.headline.weight(.black)).fontWidth(.condensed)
                Spacer()
                number.padding(4).border(ink.type, width: 1)
            }
        case 2:
            HStack(spacing: 12) {
                number
                Rectangle().frame(width: 1, height: 16)
                title.font(.subheadline.weight(.medium)).tracking(1)
                Spacer()
            }
        case 3:
            HStack {
                Image(systemName: "opticaldisc")
                Spacer()
                title.font(.system(.headline, design: .rounded)).italic()
                Spacer()
                Image(systemName: "opticaldisc")
            }
        default:
            HStack {
                number
                Spacer()
                title.font(.system(.body, design: .serif, weight: .bold))
            }
        }
    }

    private var ridge: some View {
        LinearGradient(stops: [
            .init(color: .black.opacity(0.44), location: 0),
            .init(color: .white.opacity(0.58), location: 0.055),
            .init(color: .white.opacity(0.09), location: 0.2),
            .init(color: .clear, location: 0.48),
            .init(color: .black.opacity(0.08), location: 0.79),
            .init(color: .black.opacity(0.5), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }

    private var jacket: some View {
        Rectangle().fill(ink.paper)
            .overlay {
                ArtworkThumbnailView(url: record.cover, cornerRadius: 0, fallbackAccent: ink.type)
            }
            .overlay(alignment: .leading) {
                LinearGradient(colors: [.black.opacity(0.5), .white.opacity(0.35), .clear, .black.opacity(0.25)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: 10)
            }
            .overlay(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.title).font(.headline)
                    HStack {
                        Text(record.subtitle).font(.caption)
                        Spacer()
                        number
                    }
                }
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(16)
                .padding(.top, 20)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.85)],
                                           startPoint: .top, endPoint: .bottom))
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.28)))
            .background {
                RoundedRectangle(cornerRadius: 6).fill(ink.paper).overlay(ridge).offset(y: 7)
            }
            .shadow(color: .black.opacity(0.36), radius: 10, y: 9)
    }
}
