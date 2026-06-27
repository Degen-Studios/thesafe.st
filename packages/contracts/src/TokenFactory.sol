// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {SafeSuperToken} from "./SafeSuperToken.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ILiquidityAdapter} from "./interfaces/ILiquidityAdapter.sol";

interface IWETH {
    function deposit() external payable;
    function transfer(address to, uint256 value) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

contract TokenFactory is Ownable {

    event TokenLaunched(address indexed tokenAddress, address indexed creator, uint256 totalLiquidityETH, uint256 totalInitialSupply);

    mapping(bytes32 => address) public deployedTokens;

    constructor() Ownable(msg.sender) {}

    function calculateDeterministicAddress(bytes32 _salt, bytes memory _constructorArgs)
        public view returns (address)
    {
        bytes memory bytecode = type(SafeSuperToken).creationCode;
        bytes32 codeHash = keccak256(abi.encodePacked(bytecode, _constructorArgs));
        bytes32 addressHash = keccak256(
            abi.encodePacked(bytes1(0xff), address(this), _salt, codeHash)
        );
        return address(uint160(uint256(addressHash)));
    }

    function deployAndLaunch(
        string memory _name,
        string memory _symbol,
        bytes32 _salt,
        address _weth,
        address[] memory _adapters,
        uint256[] memory _liquidityETHAmounts,
        uint256[] memory _liquidityTokenAmounts,
        uint256[4] memory _customFees,
        uint48 _lockupDuration
    ) external payable returns (address) {
        require(msg.value > 0, "Factory: ETH required");
        require(deployedTokens[_salt] == address(0), "Factory: Salt used");

        uint256 totalETH = 0;
        uint256 totalTokens = 0;
        for(uint i=0; i<_liquidityETHAmounts.length; i++) {
            totalETH += _liquidityETHAmounts[i];
            totalTokens += _liquidityTokenAmounts[i];
        }
        require(totalETH == msg.value, "Factory: ETH Amount mismatch");

        bytes memory constructorArgs = abi.encode(_name, _symbol);
        bytes memory bytecodeAndArgs = abi.encodePacked(type(SafeSuperToken).creationCode, constructorArgs);
        address tokenAddress;

        assembly {
            tokenAddress := create2(0, add(bytecodeAndArgs, 0x20), mload(bytecodeAndArgs), _salt)
        }
        require(tokenAddress != address(0), "Factory: Deployment failed");
        deployedTokens[_salt] = tokenAddress;
        SafeSuperToken token = SafeSuperToken(tokenAddress);

        token.initialize(
            address(this),
            address(0),
            _adapters[0],
            _weth,
            owner(),
            msg.sender,
            _customFees,
            _lockupDuration
        );

        token.mint(address(this), totalTokens);
        IWETH(_weth).deposit{value: msg.value}();

        for (uint i = 0; i < _adapters.length; i++) {
            address adapter = _adapters[i];
            uint256 ethAmt = _liquidityETHAmounts[i];
            uint256 tokAmt = _liquidityTokenAmounts[i];

            if (ethAmt > 0 && tokAmt > 0) {
                token.setExempt(adapter, true);
                token.approve(adapter, tokAmt);
                IWETH(_weth).approve(adapter, ethAmt);

                try ILiquidityAdapter(adapter).addLiquidity(
                    tokenAddress,
                    _weth,
                    tokAmt,
                    ethAmt,
                    address(0)
                ) {} catch {
                    revert("Factory: Adapter liquidity failed");
                }
            }
        }

        token.transferOwnership(msg.sender);
        emit TokenLaunched(tokenAddress, msg.sender, totalETH, totalTokens);
        return tokenAddress;
    }

    function withdraw() external onlyOwner {
        (bool success, ) = payable(owner()).call{value: address(this).balance}("");
        require(success, "Withdrawal failed");
    }
}
