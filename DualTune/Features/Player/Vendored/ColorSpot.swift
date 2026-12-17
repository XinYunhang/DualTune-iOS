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
