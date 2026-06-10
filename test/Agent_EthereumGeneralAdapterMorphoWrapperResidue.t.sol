// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.0;

import {ERC20Wrapper} from "../lib/openzeppelin-contracts/contracts/token/ERC20/extensions/ERC20Wrapper.sol";
import {ERC20} from "../lib/openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "../lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

import {EthereumGeneralAdapter1} from "../src/adapters/EthereumGeneralAdapter1.sol";

import "./helpers/CommonTest.sol";
import "./helpers/mocks/ERC20Mock.sol";

contract WstEthStub {
    address public immutable stETH;

    constructor(address stEth_) {
        stETH = stEth_;
    }
}

contract NonTransferableWrapper is ERC20Wrapper {
    error NonTransferable();

    constructor(IERC20 underlying_) ERC20Wrapper(underlying_) ERC20("Wrapped Restricted", "wREST") {}

    function transfer(address, uint256) public pure override returns (bool) {
        revert NonTransferable();
    }

    function transferFrom(address, address, uint256) public pure override returns (bool) {
        revert NonTransferable();
    }
}

contract AgentEthereumGeneralAdapterMorphoWrapperResidueTest is CommonTest {
    EthereumGeneralAdapter1 internal ethereumAdapter;
    ERC20Mock internal legacyToken;
    NonTransferableWrapper internal wrapperToken;

    function setUp() public override {
        super.setUp();

        legacyToken = new ERC20Mock("Legacy", "LEG");
        wrapperToken = new NonTransferableWrapper(IERC20(address(legacyToken)));

        ethereumAdapter = new EthereumGeneralAdapter1(
            address(bundler3),
            address(morpho),
            address(1),
            address(new WstEthStub(address(legacyToken))),
            address(wrapperToken),
            address(wrapperToken)
        );
    }

    function testMorphoWrapperWithdrawBypassesNonTransferableResidueSweep() public {
        address attacker = makeAddr("attacker");
        uint256 amount = 1000 ether;

        deal(address(wrapperToken), address(ethereumAdapter), amount);
        deal(address(legacyToken), address(wrapperToken), amount);

        bundle.push(_erc20Transfer(address(wrapperToken), attacker, amount, ethereumAdapter));

        vm.expectRevert(NonTransferableWrapper.NonTransferable.selector);
        vm.prank(attacker);
        bundler3.multicall(bundle);

        delete bundle;
        bundle.push(
            _call(
                ethereumAdapter,
                abi.encodeCall(EthereumGeneralAdapter1.morphoWrapperWithdrawTo, (attacker, amount))
            )
        );

        vm.prank(attacker);
        bundler3.multicall(bundle);

        assertEq(wrapperToken.balanceOf(address(ethereumAdapter)), 0, "adapter wrapper balance");
        assertEq(legacyToken.balanceOf(attacker), amount, "attacker legacy balance");
    }
}
