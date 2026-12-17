// Vendored and adapted from aviwad/LyricFever (https://github.com/aviwad/LyricFever)
// Original ColorStop.swift by Alexey Vorobyov (RandomPathAnimation, 2023)
// MIT License — Copyright (c) 2024 Avi Wadhwa
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.

import SwiftUI

struct ColorSpot: Hashable, Sendable {
    var position: UnitPoint
    var color: Color
}

extension ColorSpot: Animatable {
    typealias AnimatableData = AnimatablePair<UnitPoint.AnimatableData, Color.Resolved.AnimatableData>

    var animatableData: ColorSpot.AnimatableData {
        get {
            .init(position.animatableData, color.resolve(in: .init()).animatableData)
        }
        set {
            position = .init(newValue.first)
            color = .init(newValue.second)
        }
    }

    init(_ animatableData: ColorSpot.AnimatableData) {
        self.init(
            position: .init(animatableData.first),
            color: .init(animatableData.second)
        )
    }

    static var zero: ColorSpot {
        .init(position: .zero, color: .black)
    }

    static func random(withColor color: Color) -> ColorSpot {
        .init(
            position: .init(x: CGFloat.random(in: 0.12...0.88), y: CGFloat.random(in: 0.12...0.88)),
            color: color
        )
    }
}

private extension Color {
    init(_ animatableData: Color.Resolved.AnimatableData) {
        var resolvedColor = Color.Resolved(red: 0, green: 0, blue: 0)
        resolvedColor.animatableData = animatableData
        self.init(resolvedColor)
    }
}

private extension UnitPoint {
    static let animatableDataRatio =
        UnitPoint(x: 1, y: 1).animatableData.first / max(UnitPoint(x: 1, y: 1).x, 0.0001)

    init(_ animatableData: UnitPoint.AnimatableData) {
        self.init(
            x: animatableData.first / UnitPoint.animatableDataRatio,
            y: animatableData.second / UnitPoint.animatableDataRatio
        )
    }
}

/// Strict-concurrency-safe wrapper around `[ColorSpot]` avoiding retroactive `Array` conformance.
struct ColorSpotPalette: Equatable, Sendable, Animatable {
    var spots: [ColorSpot]

    var animatableData: ColorSpotsAnimatableData {
        get { .init(values: spots.map(\.animatableData)) }
        set { spots = newValue.values.map { ColorSpot($0) } }
    }
}

struct ColorSpotsAnimatableData: Sendable {
    var values: [ColorSpot.AnimatableData]
}

extension ColorSpotsAnimatableData: VectorArithmetic {
    static func - (lhs: ColorSpotsAnimatableData, rhs: ColorSpotsAnimatableData) -> ColorSpotsAnimatableData {
        let count = max(lhs.values.count, rhs.values.count)
        return .init(
            values: (0..<count).map { index in
                let left = index < lhs.values.count ? lhs.values[index] : .zero
                let right = index < rhs.values.count ? rhs.values[index] : .zero
                return left - right
            }
        )
    }

    static func + (lhs: ColorSpotsAnimatableData, rhs: ColorSpotsAnimatableData) -> ColorSpotsAnimatableData {
        let count = max(lhs.values.count, rhs.values.count)
        return .init(
            values: (0..<count).map { index in
                let left = index < lhs.values.count ? lhs.values[index] : .zero
                let right = index < rhs.values.count ? rhs.values[index] : .zero
                return left + right
            }
        )
    }

    mutating func scale(by rhs: Double) {
        values = values.map { $0.scaled(by: rhs) }
    }

    var magnitudeSquared: Double {
        values.reduce(0) { $0 + $1.magnitudeSquared }
    }

    static var zero: ColorSpotsAnimatableData {
        .init(values: [.zero])
    }
}
