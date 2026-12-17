// Vendored from aviwad/LyricFever (https://github.com/aviwad/LyricFever)
//  QQMusicDES.swift
//  Lyric Fever
//
//  QQ Music's QRC lyrics are encrypted with a non-standard DES/3DES variant — it reverses
//  byte order within each 32-bit half-block when indexing bits, so Apple's CryptoKit/
//  CommonCrypto DES implementations (which assume standard bit ordering) can't decrypt it.
//  This is a direct line-for-line port of the custom bit-twiddling DES implementation from
//  jkbhuan/qrc2lrc's qrc/des.go (https://github.com/jkbhuan/qrc2lrc, MIT licensed), which
//  itself credits WXRIW/QQMusicDecoder (DESHelper.cs) and L-1124/QQMusicApi
//  (algorithms/tripledes.py) as the source of this reverse-engineered variant.
//
//  Derived from jkbhuan/qrc2lrc, Copyright (c) 2026 jkbhuan, used under the MIT License
//  (https://github.com/jkbhuan/qrc2lrc/blob/main/LICENSE).

import Foundation

enum QQMusicDES {
    private enum Mode {
        case encrypt
        case decrypt
    }

    private static let sbox: [[Int]] = [
        [14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
         0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
         4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
         15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13],
        [15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
         3, 13, 4, 7, 15, 2, 8, 15, 12, 0, 1, 10, 6, 9, 11, 5,
         0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
         13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9],
        [10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
         13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
         13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
         1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12],
        [7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
         13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
         10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
         3, 15, 0, 6, 10, 10, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14],
        [2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
         14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
         4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
         11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3],
        [12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
         10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
         9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
         4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13],
        [4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
         13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
         1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
         6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12],
        [13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
         1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
         7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
         2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11]
    ]

    // Byte order is reversed within each 32-bit half-block (vs. standard DES bit numbering).
    private static func bitnum(_ a: [UInt8], _ b: Int, _ c: Int) -> Int {
        let byte = a[(b / 32) * 4 + 3 - (b % 32) / 8]
        return ((Int(byte) >> (7 - b % 8)) & 1) << c
    }

    private static func bitnumIntr(_ a: Int, _ b: Int, _ c: Int) -> Int {
        ((a >> (31 - b)) & 1) << c
    }

    private static func bitnumIntl(_ a: Int, _ b: Int, _ c: Int) -> Int {
        ((a << b) & 0x80000000) >> c
    }

    private static func sboxBit(_ a: Int) -> Int {
        (a & 32) | ((a & 31) >> 1) | ((a & 1) << 4)
    }

    private static func initialPermutation(_ input: [UInt8]) -> (Int, Int) {
        let s0 =
            bitnum(input, 57, 31) | bitnum(input, 49, 30) | bitnum(input, 41, 29) | bitnum(input, 33, 28) |
            bitnum(input, 25, 27) | bitnum(input, 17, 26) | bitnum(input, 9, 25) | bitnum(input, 1, 24) |
            bitnum(input, 59, 23) | bitnum(input, 51, 22) | bitnum(input, 43, 21) | bitnum(input, 35, 20) |
            bitnum(input, 27, 19) | bitnum(input, 19, 18) | bitnum(input, 11, 17) | bitnum(input, 3, 16) |
            bitnum(input, 61, 15) | bitnum(input, 53, 14) | bitnum(input, 45, 13) | bitnum(input, 37, 12) |
            bitnum(input, 29, 11) | bitnum(input, 21, 10) | bitnum(input, 13, 9) | bitnum(input, 5, 8) |
            bitnum(input, 63, 7) | bitnum(input, 55, 6) | bitnum(input, 47, 5) | bitnum(input, 39, 4) |
            bitnum(input, 31, 3) | bitnum(input, 23, 2) | bitnum(input, 15, 1) | bitnum(input, 7, 0)
        let s1 =
            bitnum(input, 56, 31) | bitnum(input, 48, 30) | bitnum(input, 40, 29) | bitnum(input, 32, 28) |
            bitnum(input, 24, 27) | bitnum(input, 16, 26) | bitnum(input, 8, 25) | bitnum(input, 0, 24) |
            bitnum(input, 58, 23) | bitnum(input, 50, 22) | bitnum(input, 42, 21) | bitnum(input, 34, 20) |
            bitnum(input, 26, 19) | bitnum(input, 18, 18) | bitnum(input, 10, 17) | bitnum(input, 2, 16) |
            bitnum(input, 60, 15) | bitnum(input, 52, 14) | bitnum(input, 44, 13) | bitnum(input, 36, 12) |
            bitnum(input, 28, 11) | bitnum(input, 20, 10) | bitnum(input, 12, 9) | bitnum(input, 4, 8) |
            bitnum(input, 62, 7) | bitnum(input, 54, 6) | bitnum(input, 46, 5) | bitnum(input, 38, 4) |
            bitnum(input, 30, 3) | bitnum(input, 22, 2) | bitnum(input, 14, 1) | bitnum(input, 6, 0)
        return (s0, s1)
    }

    private static func inversePermutation(_ s0: Int, _ s1: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 8)
        data[3] = UInt8(bitnumIntr(s1, 7, 7) | bitnumIntr(s0, 7, 6) | bitnumIntr(s1, 15, 5) | bitnumIntr(s0, 15, 4) | bitnumIntr(s1, 23, 3) | bitnumIntr(s0, 23, 2) | bitnumIntr(s1, 31, 1) | bitnumIntr(s0, 31, 0))
        data[2] = UInt8(bitnumIntr(s1, 6, 7) | bitnumIntr(s0, 6, 6) | bitnumIntr(s1, 14, 5) | bitnumIntr(s0, 14, 4) | bitnumIntr(s1, 22, 3) | bitnumIntr(s0, 22, 2) | bitnumIntr(s1, 30, 1) | bitnumIntr(s0, 30, 0))
        data[1] = UInt8(bitnumIntr(s1, 5, 7) | bitnumIntr(s0, 5, 6) | bitnumIntr(s1, 13, 5) | bitnumIntr(s0, 13, 4) | bitnumIntr(s1, 21, 3) | bitnumIntr(s0, 21, 2) | bitnumIntr(s1, 29, 1) | bitnumIntr(s0, 29, 0))
        data[0] = UInt8(bitnumIntr(s1, 4, 7) | bitnumIntr(s0, 4, 6) | bitnumIntr(s1, 12, 5) | bitnumIntr(s0, 12, 4) | bitnumIntr(s1, 20, 3) | bitnumIntr(s0, 20, 2) | bitnumIntr(s1, 28, 1) | bitnumIntr(s0, 28, 0))
        data[7] = UInt8(bitnumIntr(s1, 3, 7) | bitnumIntr(s0, 3, 6) | bitnumIntr(s1, 11, 5) | bitnumIntr(s0, 11, 4) | bitnumIntr(s1, 19, 3) | bitnumIntr(s0, 19, 2) | bitnumIntr(s1, 27, 1) | bitnumIntr(s0, 27, 0))
        data[6] = UInt8(bitnumIntr(s1, 2, 7) | bitnumIntr(s0, 2, 6) | bitnumIntr(s1, 10, 5) | bitnumIntr(s0, 10, 4) | bitnumIntr(s1, 18, 3) | bitnumIntr(s0, 18, 2) | bitnumIntr(s1, 26, 1) | bitnumIntr(s0, 26, 0))
        data[5] = UInt8(bitnumIntr(s1, 1, 7) | bitnumIntr(s0, 1, 6) | bitnumIntr(s1, 9, 5) | bitnumIntr(s0, 9, 4) | bitnumIntr(s1, 17, 3) | bitnumIntr(s0, 17, 2) | bitnumIntr(s1, 25, 1) | bitnumIntr(s0, 25, 0))
        data[4] = UInt8(bitnumIntr(s1, 0, 7) | bitnumIntr(s0, 0, 6) | bitnumIntr(s1, 8, 5) | bitnumIntr(s0, 8, 4) | bitnumIntr(s1, 16, 3) | bitnumIntr(s0, 16, 2) | bitnumIntr(s1, 24, 1) | bitnumIntr(s0, 24, 0))
        return data
    }

    private static func f(_ state: Int, _ key: [Int]) -> Int {
        let t1 = bitnumIntl(state, 31, 0) | ((state & 0xF0000000) >> 1) |
            bitnumIntl(state, 4, 5) | bitnumIntl(state, 3, 6) |
            ((state & 0x0F000000) >> 3) |
            bitnumIntl(state, 8, 11) | bitnumIntl(state, 7, 12) |
            ((state & 0x00F00000) >> 5) |
            bitnumIntl(state, 12, 17) | bitnumIntl(state, 11, 18) |
            ((state & 0x000F0000) >> 7) |
            bitnumIntl(state, 16, 23)

        let t2 = bitnumIntl(state, 15, 0) | ((state & 0x0000F000) << 15) |
            bitnumIntl(state, 20, 5) | bitnumIntl(state, 19, 6) |
            ((state & 0x00000F00) << 13) |
            bitnumIntl(state, 24, 11) | bitnumIntl(state, 23, 12) |
            ((state & 0x000000F0) << 11) |
            bitnumIntl(state, 28, 17) | bitnumIntl(state, 27, 18) |
            ((state & 0x0000000F) << 9) |
            bitnumIntl(state, 0, 23)

        let lrgstate = [
            ((t1 >> 24) & 0xFF) ^ key[0],
            ((t1 >> 16) & 0xFF) ^ key[1],
            ((t1 >> 8) & 0xFF) ^ key[2],
            ((t2 >> 24) & 0xFF) ^ key[3],
            ((t2 >> 16) & 0xFF) ^ key[4],
            ((t2 >> 8) & 0xFF) ^ key[5]
        ]

        let sboxed =
            (sbox[0][sboxBit(lrgstate[0] >> 2)] << 28) |
            (sbox[1][sboxBit(((lrgstate[0] & 0x03) << 4) | (lrgstate[1] >> 4))] << 24) |
            (sbox[2][sboxBit(((lrgstate[1] & 0x0F) << 2) | (lrgstate[2] >> 6))] << 20) |
            (sbox[3][sboxBit(lrgstate[2] & 0x3F)] << 16) |
            (sbox[4][sboxBit(lrgstate[3] >> 2)] << 12) |
            (sbox[5][sboxBit(((lrgstate[3] & 0x03) << 4) | (lrgstate[4] >> 4))] << 8) |
            (sbox[6][sboxBit(((lrgstate[4] & 0x0F) << 2) | (lrgstate[5] >> 6))] << 4) |
            sbox[7][sboxBit(lrgstate[5] & 0x3F)]

        return bitnumIntl(sboxed, 15, 0) | bitnumIntl(sboxed, 6, 1) | bitnumIntl(sboxed, 19, 2) |
            bitnumIntl(sboxed, 20, 3) | bitnumIntl(sboxed, 28, 4) | bitnumIntl(sboxed, 11, 5) |
            bitnumIntl(sboxed, 27, 6) | bitnumIntl(sboxed, 16, 7) | bitnumIntl(sboxed, 0, 8) |
            bitnumIntl(sboxed, 14, 9) | bitnumIntl(sboxed, 22, 10) | bitnumIntl(sboxed, 25, 11) |
            bitnumIntl(sboxed, 4, 12) | bitnumIntl(sboxed, 17, 13) | bitnumIntl(sboxed, 30, 14) |
            bitnumIntl(sboxed, 9, 15) | bitnumIntl(sboxed, 1, 16) | bitnumIntl(sboxed, 7, 17) |
            bitnumIntl(sboxed, 23, 18) | bitnumIntl(sboxed, 13, 19) | bitnumIntl(sboxed, 31, 20) |
            bitnumIntl(sboxed, 26, 21) | bitnumIntl(sboxed, 2, 22) | bitnumIntl(sboxed, 8, 23) |
            bitnumIntl(sboxed, 18, 24) | bitnumIntl(sboxed, 12, 25) | bitnumIntl(sboxed, 29, 26) |
            bitnumIntl(sboxed, 5, 27) | bitnumIntl(sboxed, 21, 28) | bitnumIntl(sboxed, 10, 29) |
            bitnumIntl(sboxed, 3, 30) | bitnumIntl(sboxed, 24, 31)
    }

    private static func crypt(_ input: [UInt8], key: [[Int]]) -> [UInt8] {
        var (s0, s1) = initialPermutation(input)
        for idx in 0..<15 {
            let prevS1 = s1
            s1 = f(s1, key[idx]) ^ s0
            s0 = prevS1
        }
        s0 = f(s1, key[15]) ^ s0
        return inversePermutation(s0, s1)
    }

    private static let keyRndShift = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1]
    private static let keyPermC = [56, 48, 40, 32, 24, 16, 8, 0, 57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18, 10, 2, 59, 51, 43, 35]
    private static let keyPermD = [62, 54, 46, 38, 30, 22, 14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 60, 52, 44, 36, 28, 20, 12, 4, 27, 19, 11, 3]
    private static let keyCompress = [13, 16, 10, 23, 0, 4, 2, 27, 14, 5, 20, 9, 22, 18, 11, 3, 25, 7, 15, 6, 26, 19, 12, 1, 40, 51, 30, 36, 46, 54, 29, 39, 50, 44, 32, 47, 43, 48, 38, 55, 33, 52, 45, 41, 49, 35, 28, 31]

    private static func keySchedule(_ key: [UInt8], mode: Mode) -> [[Int]] {
        var schedule = [[Int]](repeating: [Int](repeating: 0, count: 6), count: 16)
        var c = 0
        for i in 0..<28 {
            c |= bitnum(key, keyPermC[i], 31 - i)
        }
        var d = 0
        for i in 0..<28 {
            d |= bitnum(key, keyPermD[i], 31 - i)
        }
        for i in 0..<16 {
            let shift = keyRndShift[i]
            c = ((c << shift) | (c >> (28 - shift))) & 0xFFFFFFF0
            d = ((d << shift) | (d >> (28 - shift))) & 0xFFFFFFF0
            let togen = mode == .decrypt ? 15 - i : i
            for j in 0..<24 {
                schedule[togen][j / 8] |= bitnumIntr(c, keyCompress[j], 7 - (j % 8))
            }
            for j in 24..<48 {
                schedule[togen][j / 8] |= bitnumIntr(d, keyCompress[j] - 27, 7 - (j % 8))
            }
        }
        return schedule
    }

    private static func tripleKeySetup(_ key: [UInt8], mode: Mode) -> [[[Int]]] {
        let k0 = Array(key[0..<8])
        let k1 = Array(key[8..<16])
        let k2 = Array(key[16..<24])
        if mode == .encrypt {
            return [keySchedule(k0, mode: .encrypt), keySchedule(k1, mode: .decrypt), keySchedule(k2, mode: .encrypt)]
        } else {
            return [keySchedule(k2, mode: .decrypt), keySchedule(k1, mode: .encrypt), keySchedule(k0, mode: .decrypt)]
        }
    }

    private static func tripleCrypt(_ data: [UInt8], key: [[[Int]]]) -> [UInt8] {
        var d = data
        for stage in key {
            d = crypt(d, key: stage)
        }
        return d
    }

    /// ECB-mode 3DES decrypt. `key` must be at least 24 bytes.
    static func tripleDESDecryptECB(_ data: [UInt8], key: [UInt8]) -> [UInt8] {
        let schedule = tripleKeySetup(key, mode: .decrypt)
        let blockCount = data.count / 8
        var out = [UInt8]()
        out.reserveCapacity(data.count)
        for blockIndex in 0..<blockCount {
            let block = Array(data[(blockIndex * 8)..<(blockIndex * 8 + 8)])
            out.append(contentsOf: tripleCrypt(block, key: schedule))
        }
        out.append(contentsOf: data[(blockCount * 8)...])
        return out
    }
}
