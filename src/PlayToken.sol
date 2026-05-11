// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {
    AccessControlDefaultAdminRules
} from "@openzeppelin/contracts/access/extensions/AccessControlDefaultAdminRules.sol";
import {ERC20} from "solady/tokens/ERC20.sol";

import {IPlayToken} from "./interfaces/IPlayToken.sol";

/// @title PlayToken
/// @notice In-game PLAY: 6-decimal ERC-20 with role-gated mint/burn and a pause flag that blocks `transfer`, `transferFrom`, `_mint`, and `_burn` on this deployment.
/// @dev Combines Solady `ERC20` with OpenZeppelin `AccessControlDefaultAdminRules` (configured with delay 0 — two-step default admin transfer still enforced by that module). EIP-712 name hash fixed at `_constantNameHash`; `_givePermit2InfiniteAllowance` returns false, while EIP-2612 `permit` inherited from Solady remains usable.
contract PlayToken is ERC20, AccessControlDefaultAdminRules, IPlayToken {
    error EnforcedPause();
    error AlreadyPaused();
    error AlreadyNotPaused();

    bytes32 public constant MINTER_ROLE = keccak256("MINTER_ROLE");

    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    /// @dev Precomputed EIP-712 name hash matching `name()`; avoids hashing the name string per permit sign.
    bytes32 internal constant CONSTANT_NAME_HASH = keccak256(bytes("PlayToken"));

    bool internal _paused;

    event PauseStateChanged(bool paused);

    /// @param initialAdmin Account receiving `DEFAULT_ADMIN_ROLE` from `AccessControlDefaultAdminRules` (must be non-zero). Also receives `MINTER_ROLE` and `PAUSER_ROLE` initially.
    constructor(address initialAdmin) AccessControlDefaultAdminRules(0, initialAdmin) {
        _grantRole(MINTER_ROLE, initialAdmin);
        _grantRole(PAUSER_ROLE, initialAdmin);
    }

    function name() public pure override returns (string memory) {
        return "PlayToken";
    }

    function symbol() public pure override returns (string memory) {
        return "PLAY";
    }

    function decimals() public pure override returns (uint8) {
        return 6;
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

    /// @inheritdoc IPlayToken
    function paused() public view override(IPlayToken) returns (bool) {
        return _paused;
    }

    /// @inheritdoc IPlayToken
    function pause() external override onlyRole(PAUSER_ROLE) {
        if (_paused) revert AlreadyPaused();
        _paused = true;
        emit PauseStateChanged(true);
    }

    /// @inheritdoc IPlayToken
    function unpause() external override onlyRole(PAUSER_ROLE) {
        if (!_paused) revert AlreadyNotPaused();
        _paused = false;
        emit PauseStateChanged(false);
    }

    /// @inheritdoc ERC20
    function transfer(address to, uint256 amount) public override returns (bool) {
        _requireNotPausedTransfer();
        return super.transfer(to, amount);
    }

    /// @inheritdoc ERC20
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        _requireNotPausedTransfer();
        return super.transferFrom(from, to, amount);
    }

    /// @inheritdoc ERC20
    function _mint(address to, uint256 amount) internal override {
        _requireNotPausedTransfer();
        super._mint(to, amount);
    }

    /// @inheritdoc ERC20
    function _burn(address from, uint256 amount) internal override {
        _requireNotPausedTransfer();
        super._burn(from, amount);
    }

    /// @inheritdoc IPlayToken
    function mint(address to, uint256 amount) external virtual override onlyRole(MINTER_ROLE) {
        _mint(to, amount);
    }

    /// @inheritdoc IPlayToken
    function burn(uint256 amount) external virtual override {
        _burn(msg.sender, amount);
    }

    /// @inheritdoc IPlayToken
    function burnFrom(address from, uint256 amount) external virtual override {
        _spendAllowance(from, msg.sender, amount);
        _burn(from, amount);
    }

    /// @inheritdoc ERC20
    function _beforeTokenTransfer(
        address,
        /* from */
        address,
        /* to */
        uint256 /* amount */
    )
        internal
        virtual
        override
    {
        // Pause is enforced on `transfer`, `transferFrom`, `_mint`, and `_burn`; hook body intentionally empty like Solady default.
    }

    /// @inheritdoc ERC20
    function _constantNameHash() internal pure override returns (bytes32 result) {
        result = CONSTANT_NAME_HASH;
    }

    /// @inheritdoc ERC20
    /// @dev Returns false so Solady does not adopt Permit2 infinite-allowance semantics; standard EIP-2612 permits still apply where enabled.
    function _givePermit2InfiniteAllowance() internal pure override returns (bool) {
        return false;
    }

    /// @dev Reverts with `EnforcedPause` when `_paused` is true; used before any enforced movement or supply mutation.
    function _requireNotPausedTransfer() private view {
        if (_paused) revert EnforcedPause();
    }
}
