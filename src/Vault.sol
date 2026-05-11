// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {
    AccessControlDefaultAdminRules
} from "@openzeppelin/contracts/access/extensions/AccessControlDefaultAdminRules.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {IPlayToken} from "./interfaces/IPlayToken.sol";
import {IVault} from "./interfaces/IVault.sol";

/// @title Vault
/// @notice Locks accepted stablecoins 1:1 against PLAY mint/burn plumbing and aggregates reserve accounting for treasury views and house bookkeeping.
/// @dev `totalReserves()` reads a running sum `_totalReservesCached` maintained whenever `reserves` change, so aggregation is O(1). `DEFAULT_ADMIN_ROLE` lifecycle is governed by OpenZeppelin `AccessControlDefaultAdminRules` (configured with zero delay here). Solady `nonReentrant` guards cross-call user entrypoints below.
contract Vault is AccessControlDefaultAdminRules, Pausable, ReentrancyGuard, IVault {
    error ZeroAddress();
    error ZeroAmount();
    error StablecoinNotAccepted();
    error StablecoinAlreadyAccepted();
    error InsufficientReserves();
    error InsufficientHouseReserve();
    error PlayTokenPaused();

    bytes32 public constant HOUSE_ROLE = keccak256("HOUSE_ROLE");

    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    bytes32 public constant ROULETTE_ROLE = keccak256("ROULETTE_ROLE");

    IPlayToken internal immutable _playToken;

    address internal immutable _houseReserveWallet;

    mapping(address stablecoin => uint256 amount) public reserves;

    mapping(address stablecoin => bool isAccepted) public acceptedStablecoins;

    uint256 public houseReserveBalance;

    /// @dev Sum of `reserves` across accepted stablecoins maintained alongside each mutating vault path sharing that mapping; exposes O(1) `totalReserves()`.
    uint256 internal _totalReservesCached;

    address[] internal _acceptedStablecoinList;

    event Deposit(address indexed user, address indexed stablecoin, uint256 amount);

    event Redeem(address indexed user, address indexed stablecoin, uint256 amount);

    event HouseProfitWithdrawn(address indexed recipient, address indexed stablecoin, uint256 amount);

    event HouseLiquidityDeposited(address indexed caller, address indexed stablecoin, uint256 amount);

    event AcceptedStablecoinAdded(address indexed token);

    /// @param playToken_ PLAY token the vault burns and mints; must not be zero.
    /// @param houseReserveWallet_ Address that receives PLAY from `depositHouseLiquidity`; must not be zero.
    /// @param initialAdmin Receiver of `DEFAULT_ADMIN_ROLE` (non-zero per `AccessControlDefaultAdminRules` constructor checks).
    constructor(IPlayToken playToken_, address houseReserveWallet_, address initialAdmin)
        AccessControlDefaultAdminRules(0, initialAdmin)
    {
        if (address(playToken_) == address(0)) revert ZeroAddress();
        if (houseReserveWallet_ == address(0)) revert ZeroAddress();

        _playToken = playToken_;
        _houseReserveWallet = houseReserveWallet_;
    }

    /// @inheritdoc AccessControlDefaultAdminRules
    function supportsInterface(bytes4 interfaceId)
        public
        view
        virtual
        override(AccessControlDefaultAdminRules)
        returns (bool)
    {
        return super.supportsInterface(interfaceId);
    }

    /// @inheritdoc IVault
    function paused() public view override(Pausable, IVault) returns (bool) {
        return super.paused();
    }

    /// @inheritdoc IVault
    function playToken() external view returns (IPlayToken) {
        return _playToken;
    }

    /// @inheritdoc IVault
    function houseReserveWallet() external view returns (address) {
        return _houseReserveWallet;
    }

    /// @inheritdoc IVault
    /// @dev Checks-effects-interactions: acceptability + vault pause + PLAY pause, mutate `reserves` and `_totalReservesCached`, pull stablecoins, then mint PLAY. Stateful updates occur before external calls; failures in `mint` unwind the tx.
    function deposit(address stablecoin, uint256 amount) external override nonReentrant whenNotPaused {
        if (!acceptedStablecoins[stablecoin]) revert StablecoinNotAccepted();
        if (amount == 0) revert ZeroAmount();
        IPlayToken pt = _playToken;
        if (pt.paused()) revert PlayTokenPaused();

        reserves[stablecoin] += amount;
        _totalReservesCached += amount;

        SafeTransferLib.safeTransferFrom(stablecoin, msg.sender, address(this), amount);
        pt.mint(msg.sender, amount);

        emit Deposit(msg.sender, stablecoin, amount);
    }

    /// @inheritdoc IVault
    /// @dev Same ordering as `deposit`. PLAY is minted to `_houseReserveWallet`, not caller; caller supplies stablecoins (`HOUSE_ROLE` only).
    function depositHouseLiquidity(address stablecoin, uint256 amount)
        external
        override
        nonReentrant
        whenNotPaused
        onlyRole(HOUSE_ROLE)
    {
        if (!acceptedStablecoins[stablecoin]) revert StablecoinNotAccepted();
        if (amount == 0) revert ZeroAmount();
        IPlayToken pt = _playToken;
        if (pt.paused()) revert PlayTokenPaused();

        reserves[stablecoin] += amount;
        _totalReservesCached += amount;

        SafeTransferLib.safeTransferFrom(stablecoin, msg.sender, address(this), amount);
        pt.mint(_houseReserveWallet, amount);

        emit HouseLiquidityDeposited(msg.sender, stablecoin, amount);
    }

    /// @inheritdoc IVault
    /// @dev All accepted stablecoins are fungible PLAY liabilities at 1:1 in this vault; callers choose which `stablecoin` bucket draws down. Operational risk around instrument mix versus redeem path stays governance / off-chain surveillance.
    function redeem(address stablecoin, uint256 amount) external override nonReentrant whenNotPaused {
        if (!acceptedStablecoins[stablecoin]) revert StablecoinNotAccepted();
        if (amount == 0) revert ZeroAmount();
        if (reserves[stablecoin] < amount) revert InsufficientReserves();
        IPlayToken pt = _playToken;
        if (pt.paused()) revert PlayTokenPaused();

        reserves[stablecoin] -= amount;
        unchecked {
            _totalReservesCached -= amount;
        }

        pt.burnFrom(msg.sender, amount);
        SafeTransferLib.safeTransfer(stablecoin, msg.sender, amount);

        emit Redeem(msg.sender, stablecoin, amount);
    }

    /// @inheritdoc IVault
    /// @dev HOUSE_ROLE account must hold PLAY and set `approve` on this vault for `amount`; tokens are pulled from `msg.sender`, never directly from `_houseReserveWallet`.
    function withdrawHouseProfit(address stablecoin, uint256 amount)
        external
        override
        nonReentrant
        onlyRole(HOUSE_ROLE)
    {
        if (!acceptedStablecoins[stablecoin]) revert StablecoinNotAccepted();
        if (amount == 0) revert ZeroAmount();
        IPlayToken pt = _playToken;
        address playAddr = address(pt);
        if (pt.paused()) revert PlayTokenPaused();
        if (houseReserveBalance < amount) revert InsufficientHouseReserve();
        if (reserves[stablecoin] < amount) revert InsufficientReserves();

        houseReserveBalance -= amount;
        reserves[stablecoin] -= amount;
        unchecked {
            _totalReservesCached -= amount;
        }

        SafeTransferLib.safeTransferFrom(playAddr, msg.sender, address(this), amount);
        pt.burn(amount);
        SafeTransferLib.safeTransfer(stablecoin, msg.sender, amount);

        emit HouseProfitWithdrawn(msg.sender, stablecoin, amount);
    }

    /// @inheritdoc IVault
    function addAcceptedStablecoin(address token) external override onlyRole(DEFAULT_ADMIN_ROLE) {
        if (token == address(0)) revert ZeroAddress();
        if (acceptedStablecoins[token]) revert StablecoinAlreadyAccepted();

        acceptedStablecoins[token] = true;
        _acceptedStablecoinList.push(token);

        emit AcceptedStablecoinAdded(token);
    }

    /// @inheritdoc IVault
    function totalReserves() external view override returns (uint256 total) {
        return _totalReservesCached;
    }

    /// @inheritdoc IVault
    /// @dev Credits `houseReserveBalance` blindly: no on-chain PLAY balance assertion. Callers (`ROULETTE_ROLE`) must only invoke after HOUSE PLAY has landed on `_houseReserveWallet` in the same loss settlement path this mirrors.
    function notifyHouseContribution(uint256 amount) external override nonReentrant onlyRole(ROULETTE_ROLE) {
        if (amount == 0) revert ZeroAmount();
        houseReserveBalance += amount;
    }

    /// @inheritdoc IVault
    function pause() external override(IVault) onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /// @inheritdoc IVault
    function unpause() external override(IVault) onlyRole(PAUSER_ROLE) {
        _unpause();
    }
}
