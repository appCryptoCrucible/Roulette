// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {LibBitmap} from "solady/utils/LibBitmap.sol";

/// @notice Internal European (0–36) layout + gross payouts; inlined into `Roulette`.
/// @dev Bet type IDs for `Roulette.betType`:
/// BET_STRAIGHT(0): `betValue` = pocket 0..36.
/// BET_RED_BLACK(1): `betValue` 0 = red, 1 = black; 0 (green) loses both.
/// BET_ODD_EVEN(2): 0 = even, 1 = odd among 1..36; pocket 0 loses both.
/// BET_HIGH_LOW(3): 0 = low 1..18, 1 = high 19..36; 0 loses.
/// BET_DOZEN(4): 0 = 1–12, 1 = 13–24, 2 = 25–36; 0 loses.
/// BET_COLUMN(5): columns by (result-1)%3 → encoded 0 first (≡1 mod 3 …), 1 second, 2 third; 0 loses.
/// BET_SPLIT(6): `betValue` = index 0..59 into tableau Euclidean neighbour pairs (+ 0|1 / 0|2 / 0|3 splits).
/// BET_STREET(7): `betValue` 0..11 → street {3k+1,3k+2,3k+3}.
/// BET_CORNER(8): index 0..21 into contiguous 2×2 cloth blocks.
/// BET_LINE(9): index 0..10 → adjacent pair of horizontal streets (6 pockets).
library RouletteLib {
    error UnsupportedBet();

    uint8 internal constant BET_STRAIGHT = 0;
    uint8 internal constant BET_RED_BLACK = 1;
    uint8 internal constant BET_ODD_EVEN = 2;
    uint8 internal constant BET_HIGH_LOW = 3;
    uint8 internal constant BET_DOZEN = 4;
    uint8 internal constant BET_COLUMN = 5;
    uint8 internal constant BET_SPLIT = 6;
    uint8 internal constant BET_STREET = 7;
    uint8 internal constant BET_CORNER = 8;
    uint8 internal constant BET_LINE = 9;

    uint8 private constant _MAX_POCKET = 36;
    uint8 private constant _SPLIT_COUNT = 60;
    uint8 private constant _CORNER_COUNT = 22;
    uint8 private constant _STREET_COUNT = 12;
    uint8 private constant _SIXLINE_COUNT = 11;

    /// @dev Net profit multipliers (architecture §5.4); stake is returned separately by `Roulette`.
    uint256 private constant _NET_STRAIGHT = 35;
    uint256 private constant _NET_SPLIT = 17;
    uint256 private constant _NET_STREET = 11;
    uint256 private constant _NET_CORNER = 8;
    uint256 private constant _NET_LINE = 5;
    uint256 private constant _NET_DOZEN_COL = 2;
    uint256 private constant _NET_EVEN_MONEY = 1;

    /// @notice 60 tableau-adjacent split pairs `[a,b]` packed sequentially (120 bytes).
    bytes private constant _SPLIT_PAIRS =
        hex"00010002000301020104020302050306040504070506050806090708070a0809080b090c0a0b0a0d0b0c0b0e0c0f0d0e0d100e0f0e110f121011101311121114121513141316141514171518161716191718171a181b191a191c1a1b1a1d1b1e1c1d1c1f1d1e1d201e211f201f2220212023212422232324";

    /// @notice 22 corner quads flattened (4 × 22 bytes).
    bytes private constant _CORNER_QUADS =
        hex"0102040502030506040507080506080907080a0b08090b0c0a0b0d0e0b0c0e0f0d0e10110e0f1112101113141112141513141617141517181617191a17181a1b191a1c1d1a1b1d1e1c1d1f201d1e20211f20222320212324";

    /// @notice 11 six-line groups flattened (6 × 11 bytes).
    bytes private constant _SIXLINE_FLAT =
        hex"0102030405060405060708090708090a0b0c0a0b0c0d0e0f0d0e0f101112101112131415131415161718161718191a1b191a1b1c1d1e1c1d1e1f20211f2021222324";

    function initializeRedBitmap(LibBitmap.Bitmap storage bitmap) internal {
        unchecked {
            LibBitmap.set(bitmap, 1);
            LibBitmap.set(bitmap, 3);
            LibBitmap.set(bitmap, 5);
            LibBitmap.set(bitmap, 7);
            LibBitmap.set(bitmap, 9);
            LibBitmap.set(bitmap, 12);
            LibBitmap.set(bitmap, 14);
            LibBitmap.set(bitmap, 16);
            LibBitmap.set(bitmap, 18);
            LibBitmap.set(bitmap, 19);
            LibBitmap.set(bitmap, 21);
            LibBitmap.set(bitmap, 23);
            LibBitmap.set(bitmap, 25);
            LibBitmap.set(bitmap, 27);
            LibBitmap.set(bitmap, 30);
            LibBitmap.set(bitmap, 32);
            LibBitmap.set(bitmap, 34);
            LibBitmap.set(bitmap, 36);
        }
    }

    function isRed(LibBitmap.Bitmap storage bitmap, uint8 pocket) internal view returns (bool) {
        if (pocket > _MAX_POCKET) return false;
        return LibBitmap.get(bitmap, pocket);
    }

    /// @notice False if `betType` or `betValue` is outside the supported placement domain.
    function validateBetValue(uint8 betType, uint8 betValue) internal pure returns (bool) {
        unchecked {
            if (betType == BET_STRAIGHT) return betValue <= _MAX_POCKET;
            if (betType == BET_RED_BLACK || betType == BET_ODD_EVEN || betType == BET_HIGH_LOW) {
                return betValue <= 1;
            }
            if (betType == BET_DOZEN || betType == BET_COLUMN) return betValue <= 2;
            if (betType == BET_SPLIT) return betValue < _SPLIT_COUNT;
            if (betType == BET_STREET) return betValue < _STREET_COUNT;
            if (betType == BET_CORNER) return betValue < _CORNER_COUNT;
            if (betType == BET_LINE) return betValue < _SIXLINE_COUNT;
        }
        return false;
    }

    function checkWin(uint8 betType, uint8 betValue, uint8 result, LibBitmap.Bitmap storage redBmp)
        internal
        view
        returns (bool)
    {
        if (result > _MAX_POCKET) return false;
        unchecked {
            if (betType == BET_STRAIGHT) return betValue == result;
            if (betType == BET_RED_BLACK) {
                if (result == 0) return false;
                bool ballRed = LibBitmap.get(redBmp, result);
                return (betValue == 0 && ballRed) || (betValue == 1 && !ballRed);
            }
            if (betType == BET_ODD_EVEN) {
                if (result == 0) return false;
                uint8 mod2 = uint8(uint256(result) & 1);
                return betValue == 0 ? mod2 == 0 : mod2 == 1;
            }
            if (betType == BET_HIGH_LOW) {
                if (result == 0) return false;
                if (betValue == 0) return result <= 18;
                return result >= 19;
            }
            if (betType == BET_DOZEN) {
                if (result == 0) return false;
                uint8 n = result;
                if (betValue == 0) return n <= 12;
                if (betValue == 1) return n >= 13 && n <= 24;
                return n >= 25;
            }
            if (betType == BET_COLUMN) {
                if (result == 0) return false;
                uint256 md = uint256(result) % 3;
                return betValue == 0 ? md == 1 : betValue == 1 ? md == 2 : md == 0;
            }
            if (betType == BET_SPLIT) {
                uint256 o = uint256(betValue) << 1;
                uint8 a = uint8(_SPLIT_PAIRS[o]);
                uint8 b = uint8(_SPLIT_PAIRS[o | 1]);
                return result == a || result == b;
            }
            if (betType == BET_STREET) {
                uint256 lo = uint256(betValue) * 3 + 1;
                uint256 r = result;
                return r >= lo && r <= lo + 2;
            }
            if (betType == BET_CORNER) {
                uint256 base = uint256(betValue) << 2;
                uint8 r = result;
                return uint8(_CORNER_QUADS[base]) == r || uint8(_CORNER_QUADS[base + 1]) == r
                    || uint8(_CORNER_QUADS[base + 2]) == r || uint8(_CORNER_QUADS[base + 3]) == r;
            }
            if (betType == BET_LINE) {
                uint256 base = uint256(betValue) * 6;
                uint8 r = result;
                for (uint256 i; i < 6; ++i) {
                    if (uint8(_SIXLINE_FLAT[base + i]) == r) return true;
                }
                return false;
            }
        }
        return false;
    }

    /// @notice Net PLAY profit on win (from house reserve); `Roulette` returns the stake from escrow separately.
    function calculatePayout(uint8 betType, uint256 amount) internal pure returns (uint256 payout) {
        uint256 mul;
        if (betType == BET_STRAIGHT) {
            mul = _NET_STRAIGHT;
        } else if (betType == BET_SPLIT) {
            mul = _NET_SPLIT;
        } else if (betType == BET_STREET) {
            mul = _NET_STREET;
        } else if (betType == BET_CORNER) {
            mul = _NET_CORNER;
        } else if (betType == BET_LINE) {
            mul = _NET_LINE;
        } else if (betType == BET_COLUMN || betType == BET_DOZEN) {
            mul = _NET_DOZEN_COL;
        } else if (betType == BET_RED_BLACK || betType == BET_ODD_EVEN || betType == BET_HIGH_LOW) {
            mul = _NET_EVEN_MONEY;
        } else {
            revert UnsupportedBet();
        }
        payout = FixedPointMathLib.fullMulDiv(amount, mul, 1);
    }
}
