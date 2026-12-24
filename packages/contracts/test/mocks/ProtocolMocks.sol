// packages/contracts/test/mocks/ProtocolMocks.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title MockArbSys
/// @notice Mock Arbitrum Nitro ArbSys precompile etched to 0x64 for Robinhood Chain tests.
contract MockArbSys {
    uint256 public l2BlockNumber;

    function setL2BlockNumber(uint256 num) external {
        l2BlockNumber = num;
    }

    function arbBlockNumber() external view returns (uint256) {
        return l2BlockNumber;
    }
}

/// @title RevertingEthReceiver
/// @notice Malicious/reverting ETH receiver verifying push-with-pull fallback never DoSes swaps.
contract RevertingEthReceiver {
    bool public acceptEth;

    function setAcceptEth(bool accept) external {
        acceptEth = accept;
    }

    function claim(address target, bytes calldata data) external {
        (bool ok,) = target.call(data);
        require(ok, "CLAIM_FAILED");
    }

    receive() external payable {
        require(acceptEth, "REJECT_ETH");
    }
}

/// @title GasGriefingEthReceiver
/// @notice Consumes excessive gas on receive() to verify the 20k push gas cap prevents DoS.
contract GasGriefingEthReceiver {
    bool public grief = true;
    uint256 public counter;

    function setGrief(bool grief_) external {
        grief = grief_;
    }

    function claim(address target, bytes calldata data) external {
        (bool ok,) = target.call(data);
        require(ok, "CLAIM_FAILED");
    }

    receive() external payable {
        if (grief) {
            for (uint256 i = 0; i < 10_000; i++) {
                counter += i;
            }
        }
    }
}
