// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {LibBitmap} from "solady/utils/LibBitmap.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {
    IVRFCoordinatorV2Plus
} from "chainlink-brownie-contracts/contracts/src/v0.8/vrf/dev/interfaces/IVRFCoordinatorV2Plus.sol";
import {VRFConsumerBaseV2Plus} from "chainlink-brownie-contracts/contracts/src/v0.8/vrf/dev/VRFConsumerBaseV2Plus.sol";
import {VRFV2PlusClient} from "chainlink-brownie-contracts/contracts/src/v0.8/vrf/dev/libraries/VRFV2PlusClient.sol";

import {IPlayToken} from "./interfaces/IPlayToken.sol";
import {IRoulette} from "./interfaces/IRoulette.sol";
import {IVault} from "./interfaces/IVault.sol";
import {RouletteLib} from "./libraries/RouletteLib.sol";

/// @title Roulette
/// @notice Single-zero roulette resolved by Chainlink VRF V2Plus: escrowed PLAY holds stakes until fulfillment or recovery timeout; winnings pay PLAY profit plus stake from liquidity on `houseReserveWallet`; losses relocate stake there and optionally credit the vault bookkeeping counter `houseReserveBalance`.
/// @dev `houseReserveWallet` must grant this contract sufficient PLAY allowance so fulfilled wins can `transferFrom` the profit leg. `maxBet()` caps stakes using PLAY on `houseReserveWallet` with baked-in worst-case multiples (straight ≈ ×35 gross need). Liquidity shortages on fulfilled wins deliberately never revert the oracle callback: emits `WinProfitShortfall`, returns stake on wins, skips profit payouts when balance or allowance are insufficient.
/// @dev Ownership split: Chainlink `ConfirmedOwner` (inside `VRFConsumerBaseV2Plus`) tracks coordinator migration ownership (`transferOwnership` / `owner()`), while privileged game ops use OpenZeppelin `AccessControl` (`DEFAULT_ADMIN_ROLE`, `PAUSER_ROLE`). OpenZeppelin `AccessControlDefaultAdminRules` cannot compose with this inherit graph because both it and Chainlink `ConfirmedOwnerWithProposal` declare `owner()` with the Chainlink variant non-virtual, so the compiler rejects Diamond ambiguity — keep broadcaster / multisig posture aligned consciously across both systems.
contract Roulette is VRFConsumerBaseV2Plus, AccessControl, Pausable, ReentrancyGuard, IRoulette {
    using LibBitmap for LibBitmap.Bitmap;

    error AddressZero();
    error InvalidBetAmount();
    error NoPendingBet();
    error NotBetPlayer();
    error RecoveryTooSoon();
    error TokenPaused();
    error InvalidRecoveryTimeout();
    error InvalidBet();
    error InsufficientHousePlayLiquidity();

    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    uint256 internal constant MAX_BET_FRACTION = 5;
    uint256 internal constant MAX_BET_FRACTION_SCALE = 100;
    uint256 internal constant MAX_PAYOUT = 35;

    /// @dev Packing: `player` (20) + `amount` (12) in one slot; `betType`, `betValue`, `placedAt` in the next. No `resolved` flag — settlement deletes the entry; a second VRF delivery hits `NoPendingBet` instead.
    struct Bet {
        address player;
        uint96 amount;
        uint8 betType;
        uint8 betValue;
        uint40 placedAt;
    }

    IPlayToken public immutable playToken;
    IVault public immutable vault;
    IVRFCoordinatorV2Plus public immutable vrfCoordinator;
    uint256 public immutable vrfSubscriptionId;
    bytes32 public immutable vrfKeyHash;
    uint32 public immutable vrfCallbackGasLimit;
    uint16 public immutable vrfRequestConfirmations;
    bool public immutable vrfNativePayment;
    address public immutable houseReserveWallet;
    uint96 public immutable minBet;
    uint256 public immutable recoveryTimeoutSeconds;

    /// @dev ABI-encoded Chainlink extra args reused on every wager request; Solidity disallows immutable dynamic `bytes`, so this persists one storage word region read per bet vs recomputation.
    bytes private _vrfExtraArgs;

    LibBitmap.Bitmap internal redsBitmap;

    mapping(uint256 requestId => Bet) public pendingBets;

    /// @param playToken_ PLAY used for escrow and payouts.
    /// @param vault_ Receives bookkeeping pings on realised losses (`notifyHouseContribution`).
    /// @param vrfCoordinator_ Address passed to Chainlink consumer base wiring `s_vrfCoordinator`.
    /// @param vrfSubscriptionId_ Funding subscription registering this consumer off-chain/on-chain per Chainlink workflows.
    /// @param vrfKeyHash_ Oracle key digest for fulfilled random requests.
    /// @param vrfCallbackGasLimit_ Gas forwarded to fulfilment path.
    /// @param vrfRequestConfirmations_ Chainlink-required minimum confirmations depth.
    /// @param vrfNativePayment_ Passed into `extraArgs.nativePayment` blob for coordinator billing mode.
    /// @param houseReserveWallet_ House PLAY wallet paying profit legs and absorbing lost stakes on settlement.
    /// @param minBet_ Minimum stake PLAY base units enforced at bet placement (`uint96` sizing).
    /// @param recoveryTimeoutSeconds_ Deadline after fulfilment starvation where players may `recoverBet`.
    /// @param initialAccessAdmin_ Receives OpenZeppelin `DEFAULT_ADMIN_ROLE` and `PAUSER_ROLE`. This differs from Chainlink consumer `owner()` (initially `msg.sender` deploying this contract unless migrated via Chainlink ownership tooling).
    constructor(
        IPlayToken playToken_,
        IVault vault_,
        address vrfCoordinator_,
        uint256 vrfSubscriptionId_,
        bytes32 vrfKeyHash_,
        uint32 vrfCallbackGasLimit_,
        uint16 vrfRequestConfirmations_,
        bool vrfNativePayment_,
        address houseReserveWallet_,
        uint96 minBet_,
        uint256 recoveryTimeoutSeconds_,
        address initialAccessAdmin_
    ) VRFConsumerBaseV2Plus(vrfCoordinator_) {
        if (address(playToken_) == address(0)) revert AddressZero();
        if (address(vault_) == address(0)) revert AddressZero();
        if (vrfCoordinator_ == address(0)) revert AddressZero();
        if (houseReserveWallet_ == address(0)) revert AddressZero();
        if (initialAccessAdmin_ == address(0)) revert AddressZero();
        if (recoveryTimeoutSeconds_ == 0) revert InvalidRecoveryTimeout();

        playToken = playToken_;
        vault = vault_;
        vrfCoordinator = IVRFCoordinatorV2Plus(vrfCoordinator_);
        vrfSubscriptionId = vrfSubscriptionId_;
        vrfKeyHash = vrfKeyHash_;
        vrfCallbackGasLimit = vrfCallbackGasLimit_;
        vrfRequestConfirmations = vrfRequestConfirmations_;
        vrfNativePayment = vrfNativePayment_;
        houseReserveWallet = houseReserveWallet_;
        minBet = minBet_;
        recoveryTimeoutSeconds = recoveryTimeoutSeconds_;

        _vrfExtraArgs = VRFV2PlusClient._argsToBytes(VRFV2PlusClient.ExtraArgsV1({nativePayment: vrfNativePayment_}));

        RouletteLib.initializeRedBitmap(redsBitmap);

        _grantRole(DEFAULT_ADMIN_ROLE, initialAccessAdmin_);
        _grantRole(PAUSER_ROLE, initialAccessAdmin_);
    }

    /// @notice Activates pause for every externally callable path guarded by `whenNotPaused`. Caller must hold `PAUSER_ROLE`.
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /// @notice Clears the pause flag set via `pause()`. Caller must hold `PAUSER_ROLE`.
    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    /// @inheritdoc IRoulette
    /// @dev PLAY balance at `houseReserveWallet`, scaled by `MAX_BET_FRACTION`, divided by `MAX_PAYOUT * MAX_BET_FRACTION_SCALE` (~ straight-up payout multiple 35 numerator). Mirrors `maxStakeReferenceFromVaultReserves()` numerator but substitutes vault backing totals.
    function maxBet() public view override returns (uint256) {
        IERC20 erc20Pt = IERC20(address(playToken));
        uint256 housePlay = erc20Pt.balanceOf(houseReserveWallet);
        return FixedPointMathLib.fullMulDiv(housePlay, MAX_BET_FRACTION, MAX_PAYOUT * MAX_BET_FRACTION_SCALE);
    }

    /// @inheritdoc IRoulette
    function maxStakeReferenceFromVaultReserves() external view returns (uint256) {
        uint256 reserves = vault.totalReserves();
        return FixedPointMathLib.fullMulDiv(reserves, MAX_BET_FRACTION, MAX_PAYOUT * MAX_BET_FRACTION_SCALE);
    }

    /// @inheritdoc IRoulette
    function housePlayLiquidity() external view returns (uint256) {
        return IERC20(address(playToken)).balanceOf(houseReserveWallet);
    }

    /// @inheritdoc IRoulette
    /// @dev Pulls escrow via allowance, asks for one random word, stores stake as `uint96(amount)` without widening checks. Stakes greater than `type(uint96).max` truncate silently in storage; enforce `amount <= type(uint96).max` **and** sane economic caps (`maxBet` alone does not bound below 2^96-1) before production use.
    function placeBet(uint8 betType, uint8 betValue, uint256 amount) external override nonReentrant whenNotPaused {
        if (playToken.paused()) revert TokenPaused();
        if (!RouletteLib.validateBetValue(betType, betValue)) revert InvalidBet();
        if (amount < uint256(minBet)) revert InvalidBetAmount();

        IERC20 erc20Pt = IERC20(address(playToken));
        uint256 housePlay = erc20Pt.balanceOf(houseReserveWallet);
        uint256 cap = FixedPointMathLib.fullMulDiv(housePlay, MAX_BET_FRACTION, MAX_PAYOUT * MAX_BET_FRACTION_SCALE);
        if (amount > cap) revert InvalidBetAmount();

        uint256 worstProfit = RouletteLib.calculatePayout(betType, amount);
        if (worstProfit > housePlay) revert InsufficientHousePlayLiquidity();

        SafeTransferLib.safeTransferFrom(address(playToken), msg.sender, address(this), amount);

        VRFV2PlusClient.RandomWordsRequest memory req = VRFV2PlusClient.RandomWordsRequest({
            keyHash: vrfKeyHash,
            subId: vrfSubscriptionId,
            requestConfirmations: vrfRequestConfirmations,
            callbackGasLimit: vrfCallbackGasLimit,
            numWords: 1,
            extraArgs: _vrfExtraArgs
        });

        uint256 requestId = s_vrfCoordinator.requestRandomWords(req);

        pendingBets[requestId] = Bet({
            player: msg.sender,
            amount: uint96(amount),
            betType: betType,
            betValue: betValue,
            placedAt: uint40(block.timestamp)
        });

        emit BetPlaced(msg.sender, requestId, betType, betValue, amount);
    }

    /// @inheritdoc IRoulette
    /// @dev Stateless recovery only manipulates escrow; any future pooled open-interest tally must decrement here symmetrically once introduced.
    function recoverBet(uint256 requestId) external override nonReentrant whenNotPaused {
        Bet storage bet = pendingBets[requestId];
        address player = bet.player;
        if (player == address(0)) revert NoPendingBet();
        if (msg.sender != player) revert NotBetPlayer();
        if (block.timestamp < uint256(bet.placedAt) + recoveryTimeoutSeconds) revert RecoveryTooSoon();

        uint256 amt = uint256(bet.amount);
        delete pendingBets[requestId];

        SafeTransferLib.safeTransfer(address(playToken), player, amt);
        emit BetRecovered(requestId, player, amt);
    }

    /// @inheritdoc VRFConsumerBaseV2Plus
    /// @dev Derives roulette outcome via `uint8(randomWords[0] % 37)`. Wins always return escrowed stake; attempts profit PLAY from house when allowance and balance suffice, otherwise emits `WinProfitShortfall` with zero profit paid. Losses send stake PLAY to `houseReserveWallet` before best-effort `vault.notifyHouseContribution`; if that hook reverts, emits `HouseContributionNotifyFailed` even though PLAY already moved — operators must reconcile Vault `houseReserveBalance` externally.
    /// @dev Reverts with `NoPendingBet` if the coordinator redelivers after this contract already cleared `pendingBets[requestId]` (idempotency for duplicate callbacks).
    function fulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) internal override {
        Bet storage betRef = pendingBets[requestId];
        if (betRef.player == address(0)) revert NoPendingBet();

        Bet memory bet = betRef;
        delete pendingBets[requestId];

        uint8 result = uint8(randomWords[0] % 37);
        bool won = RouletteLib.checkWin(bet.betType, bet.betValue, result, redsBitmap);
        uint256 stakeAmt = uint256(bet.amount);
        address player = bet.player;
        uint256 payoutPaid = 0;
        IERC20 erc20Pt = IERC20(address(playToken));
        address pt = address(playToken);

        if (won) {
            uint256 requiredProfit = RouletteLib.calculatePayout(bet.betType, stakeAmt);
            if (requiredProfit != 0) {
                uint256 bal = erc20Pt.balanceOf(houseReserveWallet);
                uint256 alw = erc20Pt.allowance(houseReserveWallet, address(this));
                if (requiredProfit <= bal && requiredProfit <= alw) {
                    SafeTransferLib.safeTransferFrom(pt, houseReserveWallet, player, requiredProfit);
                    payoutPaid = requiredProfit;
                } else {
                    emit WinProfitShortfall(requestId, player, requiredProfit);
                }
            }
            SafeTransferLib.safeTransfer(pt, player, stakeAmt);
        } else {
            SafeTransferLib.safeTransfer(pt, houseReserveWallet, stakeAmt);
            try vault.notifyHouseContribution(stakeAmt) {}
            catch {
                emit HouseContributionNotifyFailed(requestId, stakeAmt);
            }
        }

        emit BetResolved(requestId, result, won, payoutPaid);
    }

    /// @inheritdoc AccessControl
    /// @dev Delegates to OpenZeppelin ERC-165 + `AccessControl` mixins for interface discovery; coordinators do not require extra consumer selectors here today.
    function supportsInterface(bytes4 interfaceId) public view virtual override(AccessControl) returns (bool) {
        return super.supportsInterface(interfaceId);
    }
}
