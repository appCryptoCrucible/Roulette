// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {VRFV2PlusClient} from "chainlink-brownie-contracts/contracts/src/v0.8/vrf/dev/libraries/VRFV2PlusClient.sol";

/// @dev Consumer must expose `rawFulfillRandomWords` (same entrypoint as `VRFConsumerBaseV2Plus`).
interface IVRFConsumerV2Plus {
    function rawFulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) external;
}

/// @title MockVRFCoordinatorV2Plus
/// @notice Test double for subscription-style VRF v2+: `requestRandomWords` matches `IVRFCoordinatorV2Plus` calldata;
/// returns a monotonic request id; `fulfillRandomWords` calls the consumer recorded for that id.
contract MockVRFCoordinatorV2Plus {
    uint256 private _nextRequestId = 1;
    mapping(uint256 => address) internal _consumerOf;

    event RandomWordsRequested(
        uint256 indexed requestId, address indexed consumer, VRFV2PlusClient.RandomWordsRequest req
    );

    /// @return requestId Monotonic id; consumer is `msg.sender` of the request call.
    function requestRandomWords(VRFV2PlusClient.RandomWordsRequest calldata req) external returns (uint256 requestId) {
        requestId = _nextRequestId++;
        address consumer = msg.sender;
        _consumerOf[requestId] = consumer;
        emit RandomWordsRequested(requestId, consumer, req);
    }

    /// @notice Test hook: fulfills a prior request toward the consumer recorded for `requestId`.
    function fulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) external {
        address consumer = _consumerOf[requestId];
        require(consumer != address(0), "unknown request");
        IVRFConsumerV2Plus(consumer).rawFulfillRandomWords(requestId, randomWords);
    }

    function consumerOf(uint256 requestId) external view returns (address) {
        return _consumerOf[requestId];
    }

    function nextRequestId() external view returns (uint256) {
        return _nextRequestId;
    }
}
