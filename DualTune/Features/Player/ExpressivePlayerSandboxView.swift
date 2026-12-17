import SwiftUI

// MARK: - Color Hex Helper

private extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Sandbox Domain Models (Strictly Isolated Static Mock Data)

private enum SandboxArtworkStyle: Equatable, Sendable {
    case forestMeadow
    case midnightIndigo
    case sunsetAmber
}

private struct SandboxTheme: Equatable, Sendable {
    let isLightBackdrop: Bool
    let primaryTint: Color
    let secondaryTint: Color
    let miniBarTint: Color
    let primaryInk: Color
    let secondaryInk: Color
    let kickerInk: Color
    let scrubberActive: Color
    let scrubberTrack: Color
    let primaryButtonForeground: Color
    let secondaryButtonForeground: Color
    let lowerWashTop: Color
    let lowerWashBottom: Color
}

private struct SandboxLyricLine: Identifiable, Equatable, Sendable {
    let id: Int
    let time: Double
    let text: String
}

private struct SandboxTrack: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let albumKicker: String
    let subtitleMeta: String
    let duration: Double
    let style: SandboxArtworkStyle
    let theme: SandboxTheme
    let lyrics: [SandboxLyricLine]

    static let mockTracks: [SandboxTrack] = [
        SandboxTrack(
            id: "sandbox-forest-meadow",
            title: "森径来信",
            artist: "浅野优太",
            albumKicker: "Tall Grass",
            subtitleMeta: "森林邮局 · Track 01",
            duration: 234,
            style: .forestMeadow,
            theme: SandboxTheme(
                isLightBackdrop: true,
                primaryTint: Color(hex: 0x3F5F42, alpha: 0.78),
                secondaryTint: Color(hex: 0xC7E8BA, alpha: 0.62),
                miniBarTint: Color(hex: 0xC7E8BA, alpha: 0.28),
                primaryInk: Color(hex: 0x1C2F1E),
                secondaryInk: Color(hex: 0x3E5540),
                kickerInk: Color(hex: 0x3F5F42),
                scrubberActive: Color(hex: 0x3F5F42),
                scrubberTrack: Color(hex: 0x3F5F42, alpha: 0.24),
                primaryButtonForeground: .white,
                secondaryButtonForeground: Color(hex: 0x203622),
                lowerWashTop: Color(hex: 0xDCECC8, alpha: 0.38),
                lowerWashBottom: Color(hex: 0xCFE5B8, alpha: 0.58)
            ),
            lyrics: [
                SandboxLyricLine(id: 0, time: 4, text: "清晨的露水顺着蕨叶滑落草丛"),
                SandboxLyricLine(id: 1, time: 20, text: "微风把阳光拆成细碎的绿意"),
                SandboxLyricLine(id: 2, time: 36, text: "小径尽头的邮筒还留着昨日余温"),
                SandboxLyricLine(id: 3, time: 54, text: "信封上落满山雀衔来的白雏菊"),
                SandboxLyricLine(id: 4, time: 72, text: "我们在树荫交错处停下脚步"),
                SandboxLyricLine(id: 5, time: 90, text: "听风穿过枝桠像一首慢拍协奏"),
                SandboxLyricLine(id: 6, time: 108, text: "光斑在指尖轻轻起伏呼吸"),
                SandboxLyricLine(id: 7, time: 126, text: "把未寄出的句子折叠进苔藓与诗"),
                SandboxLyricLine(id: 8, time: 144, text: "云影缓慢掠过午后绵延的山坡"),
                SandboxLyricLine(id: 9, time: 162, text: "每一段旋律都像刚抽芽的青绿"),
                SandboxLyricLine(id: 10, time: 182, text: "直到夕阳把整片草海染成暖金"),
                SandboxLyricLine(id: 11, time: 204, text: "回声还在林间柔软地荡漾不停")
            ]
        ),
        SandboxTrack(
            id: "sandbox-midnight-indigo",
            title: "深海星轨",
            artist: "林屿白",
            albumKicker: "Midnight Nocturne",
            subtitleMeta: "午夜航线 · Track 02",
            duration: 262,
            style: .midnightIndigo,
            theme: SandboxTheme(
                isLightBackdrop: false,
                primaryTint: Color(hex: 0x2F4BA3, alpha: 0.78),
                secondaryTint: Color(hex: 0x8EA8FF, alpha: 0.34),
                miniBarTint: Color(hex: 0x7E9BFF, alpha: 0.24),
                primaryInk: Color(hex: 0xF6F8FF),
                secondaryInk: Color(hex: 0xBCCEFF),
                kickerInk: Color(hex: 0xA8C1FF),
                scrubberActive: Color(hex: 0xE8EEFF),
                scrubberTrack: Color.white.opacity(0.24),
                primaryButtonForeground: .white,
                secondaryButtonForeground: Color(hex: 0xF6F8FF),
                lowerWashTop: Color(hex: 0x142047, alpha: 0.34),
                lowerWashBottom: Color(hex: 0x0E1736, alpha: 0.56)
            ),
            lyrics: [
                SandboxLyricLine(id: 0, time: 4, text: "潮汐退去后海面亮起幽蓝微光"),
                SandboxLyricLine(id: 1, time: 22, text: "新月悬在天际边沿静静守望"),
                SandboxLyricLine(id: 2, time: 40, text: "极光像透明丝带在深空慢慢舒展"),
                SandboxLyricLine(id: 3, time: 58, text: "指针划过零点带走白昼的喧嚣"),
                SandboxLyricLine(id: 4, time: 78, text: "每一颗星轨都在水波里找到倒影"),
                SandboxLyricLine(id: 5, time: 98, text: "潜入靛蓝梦境听见鲸歌的低频"),
                SandboxLyricLine(id: 6, time: 118, text: "时间在这里放慢了原本的刻度"),
                SandboxLyricLine(id: 7, time: 138, text: "连呼吸也顺着浪花轻轻地摇晃"),
                SandboxLyricLine(id: 8, time: 158, text: "穿过云层缝隙的银色星尘"),
                SandboxLyricLine(id: 9, time: 180, text: "为夜航船只点亮不变的航向"),
                SandboxLyricLine(id: 10, time: 204, text: "纵使深海无垠却从不觉得孤单"),
                SandboxLyricLine(id: 11, time: 228, text: "黎明之前星辰仍旧温柔地闪烁")
            ]
        ),
        SandboxTrack(
            id: "sandbox-sunset-amber",
            title: "琥珀黄昏",
            artist: "夏至电台",
            albumKicker: "Golden Hour",
            subtitleMeta: "海岸公路 · Track 03",
            duration: 218,
            style: .sunsetAmber,
            theme: SandboxTheme(
                isLightBackdrop: false,
                primaryTint: Color(hex: 0x8F3914, alpha: 0.80),
                secondaryTint: Color(hex: 0xFFB76B, alpha: 0.36),
                miniBarTint: Color(hex: 0xFFA952, alpha: 0.25),
                primaryInk: Color(hex: 0xFFF8F0),
                secondaryInk: Color(hex: 0xFFE0BF),
                kickerInk: Color(hex: 0xFFD5A3),
                scrubberActive: Color(hex: 0xFFF0DB),
                scrubberTrack: Color.white.opacity(0.26),
                primaryButtonForeground: Color(hex: 0xFFF8F0),
                secondaryButtonForeground: Color(hex: 0xFFF8F0),
                lowerWashTop: Color(hex: 0x5E220B, alpha: 0.32),
                lowerWashBottom: Color(hex: 0x3D1506, alpha: 0.54)
            ),
            lyrics: [
                SandboxLyricLine(id: 0, time: 4, text: "车窗摇下一半迎来海岸咸湿晚风"),
                SandboxLyricLine(id: 1, time: 18, text: "天边云朵正燃起橘子汽水的色温"),
                SandboxLyricLine(id: 2, time: 34, text: "落日沉向远山把柏油路镀上金边"),
                SandboxLyricLine(id: 3, time: 52, text: "收音机里飘出老唱片温暖的沙沙声"),
                SandboxLyricLine(id: 4, time: 70, text: "晚霞在海面上铺开一条琥珀长廊"),
                SandboxLyricLine(id: 5, time: 88, text: "所有来不及说完的心事都被照亮"),
                SandboxLyricLine(id: 6, time: 106, text: "光影一寸一寸从山脊滑向浪尖"),
                SandboxLyricLine(id: 7, time: 124, text: "像把盛夏最炽热的一刻定格成画"),
                SandboxLyricLine(id: 8, time: 142, text: "珊瑚色的云雾缠绕着灯塔剪影"),
                SandboxLyricLine(id: 9, time: 160, text: "我们在余晖尽头交换一个微笑"),
                SandboxLyricLine(id: 10, time: 178, text: "就算夜色将至也有暖意留在心底"),
                SandboxLyricLine(id: 11, time: 198, text: "伴随海浪声把黄昏写进明天的序曲")
            ]
        )
    ]
}

private enum SandboxStageMode: Equatable, Sendable {
    case cover
    case lyrics
    case queue
}

// MARK: - Pure Native Vector Artwork (Zero External Assets, Zero Metal)

private struct SandboxArtworkView: View {
    let style: SandboxArtworkStyle

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 1)

            ZStack {
                switch style {
                case .forestMeadow:
                    forestMeadowArtwork(w: w, h: h)
                case .midnightIndigo:
                    midnightIndigoArtwork(w: w, h: h)
                case .sunsetAmber:
                    sunsetAmberArtwork(w: w, h: h)
                }
            }
            .frame(width: w, height: h)
            .clipped()
        }
    }

    @ViewBuilder
    private func forestMeadowArtwork(w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(hex: 0x1F492C),
                    Color(hex: 0x3D6E42),
                    Color(hex: 0x89BD6C),
                    Color(hex: 0xCDEAA8)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Sunlit golden radial bloom from top-left
            RadialGradient(
                colors: [
                    Color(hex: 0xFFF3B0, alpha: 0.72),
                    Color(hex: 0xC7E8BA, alpha: 0.28),
                    Color.clear
                ],
                center: UnitPoint(x: 0.20, y: 0.14),
                startRadius: w * 0.04,
                endRadius: max(w, h) * 0.68
            )

            // Soft diagonal sunbeam ribbons
            Path { path in
                path.move(to: CGPoint(x: -w * 0.08, y: 0))
                path.addLine(to: CGPoint(x: w * 0.34, y: 0))
                path.addLine(to: CGPoint(x: w * 0.72, y: h * 0.62))
                path.addLine(to: CGPoint(x: w * 0.18, y: h * 0.62))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [Color(hex: 0xFFF7CA, alpha: 0.24), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )

            // Rolling back hillside
            Path { path in
                path.move(to: CGPoint(x: 0, y: h * 0.38))
                path.addCurve(
                    to: CGPoint(x: w, y: h * 0.32),
                    control1: CGPoint(x: w * 0.35, y: h * 0.26),
                    control2: CGPoint(x: w * 0.68, y: h * 0.44)
                )
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [Color(hex: 0x2B5733, alpha: 0.92), Color(hex: 0x99C775)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            // Rolling foreground meadow
            Path { path in
                path.move(to: CGPoint(x: 0, y: h * 0.48))
                path.addCurve(
                    to: CGPoint(x: w, y: h * 0.46),
                    control1: CGPoint(x: w * 0.30, y: h * 0.56),
                    control2: CGPoint(x: w * 0.72, y: h * 0.36)
                )
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [Color(hex: 0x62964D), Color(hex: 0xCBE8AE)],
                    startPoint: .topLeading,
                    endPoint: .bottom
                )
            )

            // Botanical curved stems in upper canopy
            Group {
                leafStemPath(start: CGPoint(x: w * 0.16, y: h * 0.54), end: CGPoint(x: w * 0.22, y: h * 0.21), bend: -w * 0.08)
                    .stroke(Color(hex: 0x204728, alpha: 0.75), style: StrokeStyle(lineWidth: max(2, w * 0.008), lineCap: .round))
                leafStemPath(start: CGPoint(x: w * 0.76, y: h * 0.52), end: CGPoint(x: w * 0.82, y: h * 0.14), bend: w * 0.07)
                    .stroke(Color(hex: 0x204728, alpha: 0.80), style: StrokeStyle(lineWidth: max(2, w * 0.008), lineCap: .round))
                leafStemPath(start: CGPoint(x: w * 0.62, y: h * 0.56), end: CGPoint(x: w * 0.68, y: h * 0.24), bend: -w * 0.05)
                    .stroke(Color(hex: 0x2B5733, alpha: 0.75), style: StrokeStyle(lineWidth: max(1.8, w * 0.007), lineCap: .round))
            }

            // Stylized wildflowers & sunlit pollen accents (concentrated in sharp upper half)
            wildflowerCluster(w: w, h: h)
        }
    }

    private func leafStemPath(start: CGPoint, end: CGPoint, bend: CGFloat) -> Path {
        Path { path in
            path.move(to: start)
            path.addQuadCurve(
                to: end,
                control: CGPoint(x: (start.x + end.x) * 0.5 + bend, y: (start.y + end.y) * 0.5)
            )
        }
    }

    @ViewBuilder
    private func wildflowerCluster(w: CGFloat, h: CGFloat) -> some View {
        let flowers: [(x: CGFloat, y: CGFloat, size: CGFloat, petal: Color, center: Color)] = [
            (0.76, 0.12, 0.052, Color(hex: 0xA9C6FF), Color(hex: 0xFFE58F)),
            (0.87, 0.17, 0.044, Color(hex: 0xFFFDF7), Color(hex: 0xF7BA47)),
            (0.66, 0.19, 0.042, Color(hex: 0x99B8FF), Color(hex: 0xFFE699)),
            (0.80, 0.25, 0.050, Color(hex: 0xFFD86B), Color(hex: 0xC95922)),
            (0.91, 0.29, 0.046, Color(hex: 0xFFF9EE), Color(hex: 0xF29F3D)),
            (0.69, 0.32, 0.042, Color(hex: 0xF47142), Color(hex: 0xFFF3B0)),
            (0.22, 0.20, 0.048, Color(hex: 0xFFE382), Color(hex: 0xE67E22)),
            (0.32, 0.14, 0.036, Color(hex: 0xFFF8E8), Color(hex: 0xF0A93B)),
            (0.14, 0.31, 0.040, Color(hex: 0xC7E8BA), Color(hex: 0x3F5F42))
        ]

        ForEach(Array(flowers.enumerated()), id: \.offset) { _, flower in
            let r = min(w, h) * flower.size
            ZStack {
                ForEach(0..<6, id: \.self) { idx in
                    Ellipse()
                        .fill(flower.petal)
                        .frame(width: r * 0.62, height: r * 1.15)
                        .offset(y: -r * 0.56)
                        .rotationEffect(.degrees(Double(idx) * 60))
                }
                Circle()
                    .fill(flower.center)
                    .frame(width: r * 0.56, height: r * 0.56)
            }
            .position(x: w * flower.x, y: h * flower.y)
        }

        // Floating sunlit sparkles
        let sparkles: [(CGFloat, CGFloat, CGFloat)] = [
            (0.27, 0.28, 0.016),
            (0.42, 0.22, 0.014),
            (0.54, 0.15, 0.018),
            (0.48, 0.35, 0.013),
            (0.61, 0.29, 0.015),
            (0.18, 0.12, 0.015)
        ]

        ForEach(Array(sparkles.enumerated()), id: \.offset) { _, dot in
            Circle()
                .fill(Color(hex: 0xFFF9D6, alpha: 0.85))
                .frame(width: min(w, h) * dot.2, height: min(w, h) * dot.2)
                .position(x: w * dot.0, y: h * dot.1)
        }
    }

    @ViewBuilder
    private func midnightIndigoArtwork(w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(hex: 0x070B1E),
                    Color(hex: 0x111E4D),
                    Color(hex: 0x1E367A),
                    Color(hex: 0x13204A)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Aurora ribbon curves
            Path { path in
                path.move(to: CGPoint(x: -w * 0.1, y: h * 0.28))
                path.addCurve(
                    to: CGPoint(x: w * 1.1, y: h * 0.18),
                    control1: CGPoint(x: w * 0.30, y: h * 0.10),
                    control2: CGPoint(x: w * 0.65, y: h * 0.36)
                )
                path.addLine(to: CGPoint(x: w * 1.1, y: h * 0.44))
                path.addCurve(
                    to: CGPoint(x: -w * 0.1, y: h * 0.48),
                    control1: CGPoint(x: w * 0.68, y: h * 0.56),
                    control2: CGPoint(x: w * 0.28, y: h * 0.28)
                )
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [
                        Color(hex: 0x4CE0D2, alpha: 0.22),
                        Color(hex: 0x7A94FF, alpha: 0.32),
                        Color(hex: 0x9B7BFF, alpha: 0.14)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )

            // Moon glow + crescent moon in upper left
            let moonSize = min(w, h) * 0.20
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(hex: 0xB9CBFF, alpha: 0.46), Color.clear],
                            center: .center,
                            startRadius: moonSize * 0.25,
                            endRadius: moonSize * 1.55
                        )
                    )
                    .frame(width: moonSize * 3.1, height: moonSize * 3.1)

                Circle()
                    .fill(Color(hex: 0xF5F8FF))
                    .frame(width: moonSize, height: moonSize)
                    .overlay(alignment: .topTrailing) {
                        Circle()
                            .fill(Color(hex: 0x0B1334))
                            .frame(width: moonSize * 0.84, height: moonSize * 0.84)
                            .offset(x: moonSize * 0.22, y: -moonSize * 0.12)
                    }
                    .clipShape(Circle())
            }
            .position(x: w * 0.24, y: h * 0.19)

            // Starfield
            let stars: [(CGFloat, CGFloat, CGFloat, Double)] = [
                (0.46, 0.10, 0.014, 0.92), (0.62, 0.14, 0.010, 0.78), (0.78, 0.09, 0.016, 0.95),
                (0.86, 0.22, 0.012, 0.82), (0.54, 0.25, 0.011, 0.75), (0.70, 0.29, 0.015, 0.90),
                (0.14, 0.34, 0.010, 0.72), (0.38, 0.32, 0.013, 0.85), (0.88, 0.37, 0.010, 0.68),
                (0.58, 0.41, 0.012, 0.80), (0.28, 0.42, 0.010, 0.65), (0.74, 0.45, 0.014, 0.88)
            ]

            ForEach(Array(stars.enumerated()), id: \.offset) { _, star in
                Circle()
                    .fill(Color.white.opacity(star.3))
                    .frame(width: min(w, h) * star.2, height: min(w, h) * star.2)
                    .position(x: w * star.0, y: h * star.1)
            }

            // Deep ocean horizon waves
            Path { path in
                path.move(to: CGPoint(x: 0, y: h * 0.50))
                path.addCurve(
                    to: CGPoint(x: w, y: h * 0.49),
                    control1: CGPoint(x: w * 0.32, y: h * 0.45),
                    control2: CGPoint(x: w * 0.68, y: h * 0.54)
                )
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [Color(hex: 0x244296, alpha: 0.75), Color(hex: 0x0A122D)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    @ViewBuilder
    private func sunsetAmberArtwork(w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(hex: 0x7E2514),
                    Color(hex: 0xCF4D20),
                    Color(hex: 0xF7973B),
                    Color(hex: 0xFAD37A)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Radiant golden sun disc + warm halo
            let sunSize = min(w, h) * 0.28
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(hex: 0xFFF3B8, alpha: 0.75),
                                Color(hex: 0xFFA54C, alpha: 0.26),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: sunSize * 0.3,
                            endRadius: sunSize * 1.85
                        )
                    )
                    .frame(width: sunSize * 3.7, height: sunSize * 3.7)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0xFFF8D6), Color(hex: 0xFFBC5C)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: sunSize, height: sunSize)
            }
            .position(x: w * 0.52, y: h * 0.28)

            // Floating coral dusk clouds
            Capsule()
                .fill(Color(hex: 0xFFE2AD, alpha: 0.28))
                .frame(width: w * 0.44, height: h * 0.045)
                .position(x: w * 0.26, y: h * 0.21)

            Capsule()
                .fill(Color(hex: 0xFFCA8A, alpha: 0.24))
                .frame(width: w * 0.38, height: h * 0.04)
                .position(x: w * 0.76, y: h * 0.16)

            // Distant burnt-sienna mountain ridge
            Path { path in
                path.move(to: CGPoint(x: 0, y: h * 0.44))
                path.addLine(to: CGPoint(x: w * 0.26, y: h * 0.34))
                path.addLine(to: CGPoint(x: w * 0.54, y: h * 0.42))
                path.addLine(to: CGPoint(x: w * 0.82, y: h * 0.32))
                path.addLine(to: CGPoint(x: w, y: h * 0.40))
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [Color(hex: 0x8F3514, alpha: 0.88), Color(hex: 0x521B09)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            // Foreground warm amber coast water
            Path { path in
                path.move(to: CGPoint(x: 0, y: h * 0.50))
                path.addCurve(
                    to: CGPoint(x: w, y: h * 0.52),
                    control1: CGPoint(x: w * 0.34, y: h * 0.46),
                    control2: CGPoint(x: w * 0.68, y: h * 0.56)
                )
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [Color(hex: 0xBF531E, alpha: 0.86), Color(hex: 0x451707)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }
}

// MARK: - Progressive Gaussian Blur Curtain (Full-Bleed, Zero Reflow)

private struct ProgressiveCurtainMask: View, Animatable {
    var coverage: CGFloat
    let leadOffset: CGFloat

    nonisolated var animatableData: CGFloat {
        get { coverage }
        set { coverage = newValue }
    }

    var body: some View {
        let t = min(max(coverage, 0), 1)
        let topStop = max(0, (0.36 - leadOffset) * (1 - t))
        let midStop = max(topStop, (0.49 - leadOffset * 0.5) * (1 - t))
        let solidStop = max(midStop, (0.61 - leadOffset * 0.25) * (1 - t))

        LinearGradient(
            stops: [
                .init(color: .black.opacity(t), location: 0.0),
                .init(color: .black.opacity(t), location: topStop),
                .init(color: .black.opacity(0.45 + 0.55 * t), location: midStop),
                .init(color: .black, location: solidStop),
                .init(color: .black, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private struct ProgressiveBlurBackdropView: View {
    let track: SandboxTrack
    let blurCoverage: CGFloat

    var body: some View {
        GeometryReader { geo in
            let size = geo.size

            ZStack {
                // Sharp top layer (full bleed under Dynamic Island & home indicator)
                SandboxArtworkView(style: track.style)
                    .frame(width: size.width, height: size.height)
                    .id("sharp-\(track.id)")
                    .transition(.opacity)

                // Mid-blur transition band
                SandboxArtworkView(style: track.style)
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(1.06)
                    .blur(radius: 16, opaque: true)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .mask(ProgressiveCurtainMask(coverage: blurCoverage, leadOffset: 0.06))
                    .id("mid-\(track.id)")
                    .transition(.opacity)

                // Deep frosted artwork curtain
                SandboxArtworkView(style: track.style)
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(1.10)
                    .blur(radius: 40, opaque: true)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .mask(ProgressiveCurtainMask(coverage: blurCoverage, leadOffset: 0.0))
                    .id("deep-\(track.id)")
                    .transition(.opacity)

                // Theme-tinted translucent wash for legible typography
                LinearGradient(
                    colors: [track.theme.lowerWashTop, track.theme.lowerWashBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .mask(ProgressiveCurtainMask(coverage: blurCoverage, leadOffset: 0.02))
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea(.all)
    }
}

// MARK: - Expressive Glass & Press Modifiers

private struct ExpressiveTintedGlassModifier<S: InsettableShape>: ViewModifier {
    let tint: Color
    let shape: S
    let interactive: Bool
    let isLightBackdrop: Bool

    func body(content: Content) -> some View {
        let rimOpacity = isLightBackdrop ? 0.58 : 0.34
        content
            .glassEffect(
                interactive ? .regular.tint(tint).interactive() : .regular.tint(tint),
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(rimOpacity),
                            Color.white.opacity(rimOpacity * 0.18)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
                .allowsHitTesting(false)
            }
    }
}

private extension View {
    func expressiveTintedGlass<S: InsettableShape>(
        tint: Color,
        in shape: S,
        interactive: Bool = true,
        isLightBackdrop: Bool
    ) -> some View {
        modifier(
            ExpressiveTintedGlassModifier(
                tint: tint,
                shape: shape,
                interactive: interactive,
                isLightBackdrop: isLightBackdrop
            )
        )
    }
}

private struct ExpressivePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .animation(.spring(response: 0.26, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

// MARK: - Wavy Scrubber (Native Shape + Animatable Amplitude)

private struct WavyPlayedTrackShape: Shape {
    let progress: CGFloat
    let phase: CGFloat
    var amplitude: CGFloat
    let thumbGap: CGFloat

    nonisolated var animatableData: CGFloat {
        get { amplitude }
        set { amplitude = newValue }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        let clampedProgress = min(max(progress, 0), 1)
        let thumbX = clampedProgress * rect.width
        let endX = max(0, thumbX - thumbGap)
        guard endX > 1 else { return path }

        let midY = rect.midY
        let wavelength: CGFloat = 28.0
        let angularFreq = (2.0 * .pi) / wavelength
        let step: CGFloat = 2.0

        path.move(to: CGPoint(x: 0, y: midY + sin(phase) * amplitude * taperFactor(x: 0, endX: endX)))

        var x: CGFloat = step
        while x < endX {
            let y = midY + sin(x * angularFreq + phase) * amplitude * taperFactor(x: x, endX: endX)
            path.addLine(to: CGPoint(x: x, y: y))
            x += step
        }

        let finalY = midY + sin(endX * angularFreq + phase) * amplitude * taperFactor(x: endX, endX: endX)
        path.addLine(to: CGPoint(x: endX, y: finalY))
        return path
    }

    private nonisolated func taperFactor(x: CGFloat, endX: CGFloat) -> CGFloat {
        let fadeDistance: CGFloat = 6.0
        let remaining = max(0, endX - x)
        let startFade = min(x / 4.0, 1.0)
        let endFade = min(remaining / fadeDistance, 1.0)
        return min(startFade, endFade)
    }
}

private struct WavyScrubberView: View {
    let track: SandboxTrack
    let isPlaying: Bool
    let timeAt: (Date) -> Double
    let wavePhaseAt: (Date) -> Double
    let onSeek: (Double) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDragging: Bool = false
    @State private var dragProgress: CGFloat = 0
    @State private var dragStartHaptic: Int = 0
    @State private var scrubDetentBucket: Int = -1

    var body: some View {
        TimelineView(.animation(paused: !isPlaying || isDragging)) { context in
            let now = context.date
            let liveTime = timeAt(now)
            let liveProgress = track.duration > 0 ? CGFloat(min(max(liveTime / track.duration, 0), 1)) : 0
            let displayedProgress = isDragging ? dragProgress : liveProgress
            let displayedSeconds = Double(displayedProgress) * track.duration
            let remainingSeconds = max(0, track.duration - displayedSeconds)
            let targetAmplitude: CGFloat = (isPlaying && !reduceMotion && !isDragging) ? 3.8 : 0.0
            let phase = reduceMotion ? 0.0 : CGFloat(wavePhaseAt(now))

            VStack(spacing: 6) {
                GeometryReader { geo in
                    let width = max(geo.size.width, 1)
                    let height = geo.size.height
                    let thumbX = displayedProgress * width
                    let thumbGap: CGFloat = 7.0
                    let unplayedStart = min(width, thumbX + thumbGap)
                    let unplayedWidth = max(0, width - unplayedStart)

                    ZStack(alignment: .leading) {
                        // Played wavy stroke
                        WavyPlayedTrackShape(
                            progress: displayedProgress,
                            phase: phase,
                            amplitude: targetAmplitude,
                            thumbGap: thumbGap
                        )
                        .stroke(
                            track.theme.scrubberActive,
                            style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round)
                        )
                        .animation(.spring(response: 0.45, dampingFraction: 0.72), value: targetAmplitude)

                        // Unplayed straight track
                        if unplayedWidth > 2 {
                            Capsule()
                                .fill(track.theme.scrubberTrack)
                                .frame(width: unplayedWidth, height: 3.2)
                                .offset(x: unplayedStart)
                        }

                        // Subtle end-cap dot
                        Circle()
                            .fill(track.theme.scrubberActive.opacity(0.65))
                            .frame(width: 4, height: 4)
                            .offset(x: max(0, width - 4))

                        // Crisp high-contrast vertical bar thumb
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(track.theme.scrubberActive)
                            .frame(width: 4, height: 24)
                            .scaleEffect(isDragging ? 1.18 : 1.0)
                            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: isDragging)
                            .offset(x: min(max(0, thumbX - 2), max(0, width - 4)))
                    }
                    .frame(width: width, height: height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if !isDragging {
                                    isDragging = true
                                    dragStartHaptic += 1
                                }
                                let clamped = min(max(value.location.x / width, 0), 1)
                                dragProgress = clamped
                                let bucket = Int((clamped * 20).rounded())
                                if bucket != scrubDetentBucket {
                                    scrubDetentBucket = bucket
                                }
                            }
                            .onEnded { value in
                                let clamped = min(max(value.location.x / width, 0), 1)
                                isDragging = false
                                onSeek(Double(clamped) * track.duration)
                            }
                    )
                }
                .frame(height: 36)

                HStack {
                    Text(formatTimestamp(displayedSeconds))
                    Spacer()
                    Text("-\(formatTimestamp(remainingSeconds))")
                }
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(track.theme.secondaryInk)
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: dragStartHaptic)
        .sensoryFeedback(.selection, trigger: scrubDetentBucket)
    }

    private func formatTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - Synced Mock Lyrics Scroll View (Pure Alpha Mask + Monotonic Depth Blur)

private struct SandboxLyricsScrollView: View {
    let track: SandboxTrack
    let activeLineIndex: Int
    let onTapLine: (SandboxLyricLine) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isUserScrolling: Bool = false
    @State private var resumeAutoScrollTask: Task<Void, Never>?
    @State private var tapSeekHaptic: Int = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    Color.clear.frame(height: 24)

                    ForEach(Array(track.lyrics.enumerated()), id: \.element.id) { index, line in
                        let isActive = (index == activeLineIndex)
                        let distance = abs(index - activeLineIndex)
                        lyricRow(
                            line: line,
                            isActive: isActive,
                            distance: distance,
                            proxy: proxy
                        )
                        .id(line.id)
                    }

                    Color.clear.frame(height: 90)
                }
                .padding(.horizontal, 24)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.09),
                        .init(color: .black, location: 0.86),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onScrollPhaseChange { _, newPhase in
                switch newPhase {
                case .interacting, .tracking, .decelerating:
                    resumeAutoScrollTask?.cancel()
                    if !isUserScrolling {
                        withAnimation(.smooth(duration: 0.25)) {
                            isUserScrolling = true
                        }
                    }
                case .idle:
                    resumeAutoScrollTask?.cancel()
                    resumeAutoScrollTask = Task {
                        try? await Task.sleep(for: .seconds(2.5))
                        guard !Task.isCancelled else { return }
                        withAnimation(.smooth(duration: 0.35)) {
                            isUserScrolling = false
                        }
                        if track.lyrics.indices.contains(activeLineIndex) {
                            let targetID = track.lyrics[activeLineIndex].id
                            withAnimation(.smooth(duration: 0.45)) {
                                proxy.scrollTo(targetID, anchor: .center)
                            }
                        }
                    }
                default:
                    break
                }
            }
            .onChange(of: activeLineIndex) { _, newIndex in
                guard !isUserScrolling, track.lyrics.indices.contains(newIndex) else { return }
                let targetID = track.lyrics[newIndex].id
                withAnimation(.smooth(duration: 0.45)) {
                    proxy.scrollTo(targetID, anchor: .center)
                }
            }
            .onChange(of: track.id) { _, _ in
                resumeAutoScrollTask?.cancel()
                isUserScrolling = false
                if track.lyrics.indices.contains(activeLineIndex) {
                    proxy.scrollTo(track.lyrics[activeLineIndex].id, anchor: .center)
                }
            }
            .onAppear {
                if track.lyrics.indices.contains(activeLineIndex) {
                    proxy.scrollTo(track.lyrics[activeLineIndex].id, anchor: .center)
                }
            }
            .onDisappear {
                resumeAutoScrollTask?.cancel()
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: tapSeekHaptic)
    }

    @ViewBuilder
    private func lyricRow(
        line: SandboxLyricLine,
        isActive: Bool,
        distance: Int,
        proxy: ScrollViewProxy
    ) -> some View {
        let blurRadius: CGFloat = {
            if isActive || isUserScrolling || reduceMotion {
                return 0
            }
            switch distance {
            case 0: return 0
            case 1: return 1.4
            case 2: return 2.4
            default: return 3.4
            }
        }()

        let textOpacity: Double = {
            if isActive { return 1.0 }
            if isUserScrolling { return 0.72 }
            switch distance {
            case 0: return 1.0
            case 1: return 0.46
            case 2: return 0.30
            default: return 0.18
            }
        }()

        let scale: CGFloat = isActive ? 1.0 : max(0.92, 0.96 - CGFloat(distance) * 0.008)

        Button {
            tapSeekHaptic += 1
            resumeAutoScrollTask?.cancel()
            isUserScrolling = false
            onTapLine(line)
            withAnimation(.smooth(duration: 0.45)) {
                proxy.scrollTo(line.id, anchor: .center)
            }
        } label: {
            Text(line.text)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .multilineTextAlignment(.leading)
                .lineSpacing(4)
                .foregroundStyle(track.theme.primaryInk.opacity(textOpacity))
                .frame(maxWidth: .infinity, alignment: .leading)
                .blur(radius: blurRadius)
                .scaleEffect(scale, anchor: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.smooth(duration: 0.38), value: activeLineIndex)
        .animation(.smooth(duration: 0.25), value: isUserScrolling)
    }
}

// MARK: - Full-Screen Expressive Player Stage

private struct ExpressiveFullScreenStageView: View {
    let tracks: [SandboxTrack]
    let currentIndex: Int
    let isPlaying: Bool
    @Binding var isLosslessEnabled: Bool
    let timeAt: (Date) -> Double
    let wavePhaseAt: (Date) -> Double
    let syncRevision: Int
    let onTogglePlayPause: () -> Void
    let onSeek: (Double) -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onSelectTrack: (Int) -> Void
    let onCloseFullScreen: () -> Void
    let onExitSandbox: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var stageMode: SandboxStageMode = .cover
    @State private var activeLyricIndex: Int = 0

    @State private var prevBounceTrigger: Int = 0
    @State private var nextBounceTrigger: Int = 0
    @State private var playPauseHapticTrigger: Int = 0
    @State private var segmentHapticTrigger: Int = 0
    @State private var navHapticTrigger: Int = 0

    private var track: SandboxTrack {
        tracks[currentIndex]
    }

    private var blurCoverage: CGFloat {
        stageMode == .cover ? 0.0 : 1.0
    }

    private var scheduleTaskKey: String {
        "\(track.id)-\(isPlaying)-\(syncRevision)"
    }

    var body: some View {
        ZStack {
            ProgressiveBlurBackdropView(track: track, blurCoverage: blurCoverage)

            VStack(spacing: 0) {
                topNavigationBar
                    .padding(.horizontal, 22)
                    .padding(.top, 8)

                middleStageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                bottomControlDeck
                    .padding(.horizontal, 24)
                    .padding(.bottom, 14)
            }
        }
        .preferredColorScheme(track.theme.isLightBackdrop ? .light : .dark)
        .onAppear {
            refreshActiveLyricIndex(at: .now)
        }
        .task(id: scheduleTaskKey) {
            await runLyricAndTrackScheduler()
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: playPauseHapticTrigger)
        .sensoryFeedback(.impact(weight: .medium), trigger: prevBounceTrigger)
        .sensoryFeedback(.impact(weight: .medium), trigger: nextBounceTrigger)
        .sensoryFeedback(.impact(weight: .light), trigger: segmentHapticTrigger)
        .sensoryFeedback(.impact(weight: .light), trigger: navHapticTrigger)
    }

    // MARK: - Top Navigation Bar

    private var topNavigationBar: some View {
        HStack {
            Button {
                navHapticTrigger += 1
                onCloseFullScreen()
            } label: {
                Image(systemName: "arrow.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(track.theme.secondaryButtonForeground)
                    .frame(width: 44, height: 44)
                    .expressiveTintedGlass(
                        tint: track.theme.secondaryTint,
                        in: Circle(),
                        isLightBackdrop: track.theme.isLightBackdrop
                    )
            }
            .buttonStyle(ExpressivePressButtonStyle())

            Spacer()

            Menu {
                Section("切换动态取色主题") {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, item in
                        Button {
                            navHapticTrigger += 1
                            onSelectTrack(idx)
                        } label: {
                            Label(
                                "\(item.title) · \(item.albumKicker)",
                                systemImage: idx == currentIndex ? "checkmark.circle.fill" : "music.note"
                            )
                        }
                    }
                }

                Divider()

                Button {
                    navHapticTrigger += 1
                    onSeek(0)
                } label: {
                    Label("重播本曲（0:00）", systemImage: "backward.end")
                }

                Button(role: .destructive) {
                    navHapticTrigger += 1
                    onExitSandbox()
                } label: {
                    Label("退出动效沙盒", systemImage: "xmark.circle")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(track.theme.secondaryButtonForeground)
                    .frame(width: 44, height: 44)
                    .expressiveTintedGlass(
                        tint: track.theme.secondaryTint,
                        in: Circle(),
                        isLightBackdrop: track.theme.isLightBackdrop
                    )
            }
            .buttonStyle(ExpressivePressButtonStyle())
        }
    }

    // MARK: - Zero-Reflow Middle Stage (Cover <-> Lyrics <-> Queue)

    private var middleStageContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if stageMode == .cover {
                Spacer(minLength: 0)
            }

            trackHeaderBlock
                .padding(.horizontal, 24)
                .padding(.top, stageMode == .cover ? 0 : 12)
                .padding(.bottom, stageMode == .cover ? 18 : 10)
                .geometryGroup()

            if stageMode == .lyrics {
                SandboxLyricsScrollView(
                    track: track,
                    activeLineIndex: activeLyricIndex,
                    onTapLine: { line in
                        onSeek(line.time)
                    }
                )
                .transition(.opacity)
            } else if stageMode == .queue {
                queueStageList
                    .padding(.horizontal, 24)
                    .transition(.opacity)
            }
        }
    }

    private var trackHeaderBlock: some View {
        VStack(alignment: .leading, spacing: stageMode == .cover ? 5 : 3) {
            HStack(spacing: 8) {
                Text(track.albumKicker)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(track.theme.kickerInk)

                Text(isLosslessEnabled ? "FLAC 24-bit" : "AAC 256k")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(track.theme.secondaryButtonForeground)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .expressiveTintedGlass(
                        tint: track.theme.secondaryTint,
                        in: Capsule(),
                        interactive: false,
                        isLightBackdrop: track.theme.isLightBackdrop
                    )
                    .contentTransition(.numericText())
            }

            Text(track.title)
                .font(.system(size: stageMode == .cover ? 30 : 23, weight: .bold, design: .rounded))
                .foregroundStyle(track.theme.primaryInk)
                .lineLimit(1)

            Text("\(track.artist) · \(track.subtitleMeta)")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(track.theme.secondaryInk)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var queueStageList: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, item in
                    let isCurrent = (index == currentIndex)
                    Button {
                        segmentHapticTrigger += 1
                        onSelectTrack(index)
                    } label: {
                        HStack(spacing: 14) {
                            SandboxArtworkView(style: item.style)
                                .frame(width: 50, height: 50)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .font(.headline.weight(.semibold))
                                    .foregroundStyle(isCurrent ? track.theme.primaryButtonForeground : track.theme.primaryInk)
                                Text("\(item.artist) · \(item.albumKicker)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(isCurrent ? track.theme.primaryButtonForeground.opacity(0.84) : track.theme.secondaryInk)
                            }

                            Spacer()

                            Image(systemName: isCurrent ? (isPlaying ? "waveform" : "pause.fill") : "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isCurrent ? track.theme.primaryButtonForeground : track.theme.secondaryInk)
                                .symbolEffect(.variableColor.iterative, isActive: isCurrent && isPlaying)
                        }
                        .padding(12)
                        .expressiveTintedGlass(
                            tint: isCurrent ? track.theme.primaryTint : track.theme.secondaryTint,
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous),
                            isLightBackdrop: track.theme.isLightBackdrop
                        )
                    }
                    .buttonStyle(ExpressivePressButtonStyle())
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
    }

    // MARK: - Bottom Persistent Control Deck

    private var bottomControlDeck: some View {
        VStack(spacing: 18) {
            WavyScrubberView(
                track: track,
                isPlaying: isPlaying,
                timeAt: timeAt,
                wavePhaseAt: wavePhaseAt,
                onSeek: onSeek
            )

            mainTransportControls

            connectedSegmentedPills
        }
    }

    private var mainTransportControls: some View {
        HStack(spacing: 12) {
            Button {
                prevBounceTrigger += 1
                onPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(track.theme.secondaryButtonForeground)
                    .symbolEffect(.bounce, value: prevBounceTrigger)
                    .frame(width: 60, height: 84)
                    .expressiveTintedGlass(
                        tint: track.theme.secondaryTint,
                        in: Capsule(),
                        isLightBackdrop: track.theme.isLightBackdrop
                    )
            }
            .buttonStyle(ExpressivePressButtonStyle())

            Button {
                playPauseHapticTrigger += 1
                onTogglePlayPause()
            } label: {
                let cornerRadius: CGFloat = isPlaying ? 24 : 42
                let buttonShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(track.theme.primaryButtonForeground)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 84, height: 84)
                    .expressiveTintedGlass(
                        tint: track.theme.primaryTint,
                        in: buttonShape,
                        isLightBackdrop: track.theme.isLightBackdrop
                    )
                    .animation(.spring(response: 0.4, dampingFraction: 0.72), value: isPlaying)
            }
            .buttonStyle(ExpressivePressButtonStyle())

            Button {
                nextBounceTrigger += 1
                onNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(track.theme.secondaryButtonForeground)
                    .symbolEffect(.bounce, value: nextBounceTrigger)
                    .frame(width: 60, height: 84)
                    .expressiveTintedGlass(
                        tint: track.theme.secondaryTint,
                        in: Capsule(),
                        isLightBackdrop: track.theme.isLightBackdrop
                    )
            }
            .buttonStyle(ExpressivePressButtonStyle())
        }
    }

    private var connectedSegmentedPills: some View {
        HStack(spacing: 4) {
            segmentPillButton(
                title: "歌词",
                position: .leading,
                isSelected: stageMode == .lyrics
            ) {
                toggleStageMode(.lyrics)
            }

            segmentPillButton(
                title: "无损",
                position: .middle,
                isSelected: isLosslessEnabled
            ) {
                segmentHapticTrigger += 1
                withAnimation(.spring(response: 0.38, dampingFraction: 0.74)) {
                    isLosslessEnabled.toggle()
                }
            }

            segmentPillButton(
                title: "队列",
                position: .trailing,
                isSelected: stageMode == .queue
            ) {
                toggleStageMode(.queue)
            }
        }
    }

    private enum SegmentPosition {
        case leading
        case middle
        case trailing
    }

    private func segmentPillButton(
        title: String,
        position: SegmentPosition,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let radii: RectangleCornerRadii = {
            if isSelected {
                return RectangleCornerRadii(topLeading: 21, bottomLeading: 21, bottomTrailing: 21, topTrailing: 21)
            }
            switch position {
            case .leading:
                return RectangleCornerRadii(topLeading: 21, bottomLeading: 21, bottomTrailing: 8, topTrailing: 8)
            case .middle:
                return RectangleCornerRadii(topLeading: 8, bottomLeading: 8, bottomTrailing: 8, topTrailing: 8)
            case .trailing:
                return RectangleCornerRadii(topLeading: 8, bottomLeading: 8, bottomTrailing: 21, topTrailing: 21)
            }
        }()

        let pillShape = UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)

        return Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(
                    isSelected ? track.theme.primaryButtonForeground : track.theme.secondaryButtonForeground
                )
                .frame(width: 76, height: 42)
                .expressiveTintedGlass(
                    tint: isSelected ? track.theme.primaryTint : track.theme.secondaryTint,
                    in: pillShape,
                    isLightBackdrop: track.theme.isLightBackdrop
                )
                .animation(.spring(response: 0.38, dampingFraction: 0.74), value: isSelected)
        }
        .buttonStyle(ExpressivePressButtonStyle())
    }

    // MARK: - Mode Switching & Event-Driven Lyric Scheduler

    private func toggleStageMode(_ target: SandboxStageMode) {
        segmentHapticTrigger += 1
        withAnimation(.smooth(duration: 0.5)) {
            stageMode = (stageMode == target) ? .cover : target
        }
    }

    private func refreshActiveLyricIndex(at date: Date) {
        let elapsed = timeAt(date)
        let lines = track.lyrics
        var resolved = 0
        for (idx, line) in lines.enumerated() where line.time <= elapsed + 0.12 {
            resolved = idx
        }
        activeLyricIndex = resolved
    }

    private func runLyricAndTrackScheduler() async {
        refreshActiveLyricIndex(at: .now)
        guard isPlaying else { return }

        while !Task.isCancelled {
            let nowTime = timeAt(.now)
            let lines = track.lyrics

            // Find next upcoming lyric boundary or track end
            let nextLyric = lines.enumerated().first(where: { $0.element.time > nowTime + 0.05 })
            let nextBoundaryTime = nextLyric?.element.time ?? track.duration
            let delay = max(0.05, nextBoundaryTime - nowTime)

            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }

            let updatedTime = timeAt(.now)
            if updatedTime >= track.duration - 0.05 {
                onNext()
                return
            } else {
                refreshActiveLyricIndex(at: .now)
            }
        }
    }
}

// MARK: - Sandbox Entry Shell (Minimal iOS 26 White Home + Floating Liquid Glass Mini Bar)

struct ExpressivePlayerSandboxView: View {
    @Environment(\.dismiss) private var dismiss
    @Namespace private var zoomNamespace

    private let tracks = SandboxTrack.mockTracks

    @State private var currentIndex: Int = 0
    @State private var isPlaying: Bool = true
    @State private var accumulatedTime: Double = 64.0
    @State private var playbackAnchorDate: Date = .now
    @State private var accumulatedWavePhase: Double = 0.0
    @State private var syncRevision: Int = 0
    @State private var isFullScreenPresented: Bool = false
    @State private var isLosslessEnabled: Bool = true

    @State private var miniPlayHaptic: Int = 0
    @State private var miniNextHaptic: Int = 0
    @State private var cardSelectHaptic: Int = 0

    private let waveSpeedRadiansPerSecond: Double = 2.5

    private var currentTrack: SandboxTrack {
        tracks[currentIndex]
    }

    var body: some View {
        ZStack {
            Color.white.ignoresSafeArea(.all)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    homeHeader
                    mockTrackCarousel
                    sandboxVerificationChecklist
                    openPlayerQuickCard
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
        }
        .safeAreaInset(edge: .bottom) {
            floatingMiniPlayerBar
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
        .preferredColorScheme(.light)
        .fullScreenCover(isPresented: $isFullScreenPresented) {
            ExpressiveFullScreenStageView(
                tracks: tracks,
                currentIndex: currentIndex,
                isPlaying: isPlaying,
                isLosslessEnabled: $isLosslessEnabled,
                timeAt: currentTime(at:),
                wavePhaseAt: currentWavePhase(at:),
                syncRevision: syncRevision,
                onTogglePlayPause: togglePlayPause,
                onSeek: seek(to:),
                onPrevious: previousTrack,
                onNext: nextTrack,
                onSelectTrack: { idx in
                    selectTrack(index: idx, startTime: 42.0)
                },
                onCloseFullScreen: {
                    isFullScreenPresented = false
                },
                onExitSandbox: {
                    isFullScreenPresented = false
                    dismiss()
                }
            )
            .navigationTransition(.zoom(sourceID: "expressiveSandboxPlayer", in: zoomNamespace))
        }
        .sensoryFeedback(.impact(weight: .light), trigger: miniPlayHaptic)
        .sensoryFeedback(.impact(weight: .light), trigger: miniNextHaptic)
        .sensoryFeedback(.impact(weight: .light), trigger: cardSelectHaptic)
    }

    // MARK: - Home Shell Subviews

    private var homeHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("沙盒主页")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.black)

                HStack(spacing: 6) {
                    Circle()
                        .fill(currentTrack.theme.primaryTint)
                        .frame(width: 8, height: 8)
                    Text("iOS 26 液态玻璃 × M3 Expressive · 120Hz")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.secondary)
                }
            }

            Spacer()

            Button {
                cardSelectHaptic += 1
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.82))
                    .frame(width: 38, height: 38)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .buttonStyle(ExpressivePressButtonStyle())
            .accessibilityLabel("退出动效沙盒")
        }
    }

    private var mockTrackCarousel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("内置模拟曲目（点击切换主题）")
                .font(.headline.weight(.bold))
                .foregroundStyle(Color.black)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, item in
                        let isActive = (index == currentIndex)
                        Button {
                            cardSelectHaptic += 1
                            selectTrack(index: index, startTime: 56.0)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack(alignment: .bottomTrailing) {
                                    SandboxArtworkView(style: item.style)
                                        .frame(width: 154, height: 154)
                                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                                .strokeBorder(
                                                    isActive ? item.theme.primaryTint : Color.black.opacity(0.06),
                                                    lineWidth: isActive ? 2.5 : 0.8
                                                )
                                        }

                                    if isActive {
                                        Image(systemName: isPlaying ? "waveform" : "pause.fill")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(item.theme.primaryButtonForeground)
                                            .frame(width: 30, height: 30)
                                            .glassEffect(.regular.tint(item.theme.primaryTint), in: Circle())
                                            .padding(8)
                                    }
                                }

                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.black)
                                    .lineLimit(1)

                                Text("\(item.artist) · \(item.albumKicker)")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 154, alignment: .leading)
                        }
                        .buttonStyle(ExpressivePressButtonStyle())
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var sandboxVerificationChecklist: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("实测交互规格")
                .font(.headline.weight(.bold))
                .foregroundStyle(Color.black)

            VStack(spacing: 10) {
                checklistRow(icon: "arrow.up.left.and.arrow.down.right", title: "原生 Zoom 转场", detail: "点击底部液态玻璃迷你条展开，下拉原生顺滑关闭")
                checklistRow(icon: "waveform.path", title: "Wavy Scrubber 波浪进度", detail: "播放游动 / 暂停弹簧拉直 / 拖动实时触感反馈")
                checklistRow(icon: "square.on.circle", title: "Expressive 染色形变播控", detail: "播放圆角方形 ↔ 暂停正圆 · 异形分段胶囊")
                checklistRow(icon: "text.quote", title: "零重排封面 ↔ 歌词态", detail: "封面原地不动，渐进高斯模糊幕布平滑漫延全屏")
            }
            .padding(14)
            .background(Color(hex: 0xF5F6F8))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func checklistRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(currentTrack.theme.primaryTint)
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.black)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var openPlayerQuickCard: some View {
        Button {
            cardSelectHaptic += 1
            isFullScreenPresented = true
        } label: {
            HStack {
                Label("展开全屏播放器舞台", systemImage: "play.rectangle.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(currentTrack.theme.primaryButtonForeground)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .expressiveTintedGlass(
                tint: currentTrack.theme.primaryTint,
                in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                isLightBackdrop: true
            )
        }
        .buttonStyle(ExpressivePressButtonStyle())
    }

    // MARK: - Floating Liquid Glass Mini Bar (Matched Zoom Source)

    private var floatingMiniPlayerBar: some View {
        HStack(spacing: 12) {
            Button {
                cardSelectHaptic += 1
                isFullScreenPresented = true
            } label: {
                HStack(spacing: 10) {
                    SandboxArtworkView(style: currentTrack.style)
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(currentTrack.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.black)
                            .lineLimit(1)

                        Text("\(currentTrack.artist) · \(currentTrack.albumKicker)")
                            .font(.caption)
                            .foregroundStyle(Color.black.opacity(0.62))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 10) {
                Button {
                    miniPlayHaptic += 1
                    togglePlayPause()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.black)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ExpressivePressButtonStyle())

                Button {
                    miniNextHaptic += 1
                    nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.black)
                        .symbolEffect(.bounce, value: miniNextHaptic)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ExpressivePressButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .glassEffect(.regular.tint(currentTrack.theme.miniBarTint), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(0.65), lineWidth: 0.8)
                .allowsHitTesting(false)
        }
        .shadow(color: Color.black.opacity(0.08), radius: 14, y: 6)
        .matchedTransitionSource(id: "expressiveSandboxPlayer", in: zoomNamespace)
    }

    // MARK: - Wall-Clock Playback Math (Zero Timers)

    private func currentTime(at date: Date) -> Double {
        let elapsed = isPlaying ? max(0, date.timeIntervalSince(playbackAnchorDate)) : 0
        return min(max(accumulatedTime + elapsed, 0), currentTrack.duration)
    }

    private func currentWavePhase(at date: Date) -> Double {
        let elapsed = isPlaying ? max(0, date.timeIntervalSince(playbackAnchorDate)) : 0
        return accumulatedWavePhase + elapsed * waveSpeedRadiansPerSecond
    }

    private func togglePlayPause() {
        let now = Date.now
        accumulatedTime = currentTime(at: now)
        accumulatedWavePhase = currentWavePhase(at: now)
        playbackAnchorDate = now
        withAnimation(.spring(response: 0.4, dampingFraction: 0.72)) {
            isPlaying.toggle()
        }
        syncRevision += 1
    }

    private func seek(to seconds: Double) {
        let now = Date.now
        accumulatedWavePhase = currentWavePhase(at: now)
        accumulatedTime = min(max(seconds, 0), currentTrack.duration)
        playbackAnchorDate = now
        syncRevision += 1
    }

    private func previousTrack() {
        let target = (currentIndex - 1 + tracks.count) % tracks.count
        selectTrack(index: target, startTime: 42.0)
    }

    private func nextTrack() {
        let target = (currentIndex + 1) % tracks.count
        selectTrack(index: target, startTime: 42.0)
    }

    private func selectTrack(index: Int, startTime: Double) {
        let wrapped = ((index % tracks.count) + tracks.count) % tracks.count
        let now = Date.now
        accumulatedWavePhase = currentWavePhase(at: now)
        withAnimation(.smooth(duration: 0.55)) {
            currentIndex = wrapped
        }
        accumulatedTime = min(max(startTime, 0), tracks[wrapped].duration)
        playbackAnchorDate = now
        syncRevision += 1
    }
}
