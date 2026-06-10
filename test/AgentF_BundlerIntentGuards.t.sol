// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.0;

import {IERC20} from "../lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {ERC20PermitMock} from "./helpers/mocks/ERC20PermitMock.sol";
import {ErrorsLib} from "../src/libraries/ErrorsLib.sol";
import {GeneralAdapter1} from "../src/adapters/GeneralAdapter1.sol";
import {CompoundV3MigrationAdapter} from "../src/adapters/migration/CompoundV3MigrationAdapter.sol";
import {ICompoundV3, UserCollateral} from "../src/interfaces/ICompoundV3.sol";
import {Bundler3, Call} from "../src/Bundler3.sol";

import "./helpers/LocalTest.sol";

contract AgentFReenterAttacker {
    Bundler3 internal immutable bundler3;
    Call[] internal reenterBundle;

    constructor(Bundler3 _bundler3) {
        bundler3 = _bundler3;
    }

    function setReenterBundle(Call[] calldata bundle) external {
        delete reenterBundle;
        for (uint256 i; i < bundle.length; ++i) reenterBundle.push(bundle[i]);
    }

    function attack() external {
        bundler3.reenter(reenterBundle);
    }
}

contract AgentFCompoundV3Mock is ICompoundV3 {
    address public immutable override baseToken;
    mapping(address => uint256) internal baseBalances;

    constructor(address _baseToken) {
        baseToken = _baseToken;
    }

    function setBaseBalance(address account, uint256 amount) external {
        baseBalances[account] = amount;
    }

    function name() external pure returns (string memory) {
        return "AgentF Compound V3 Mock";
    }

    function version() external pure returns (string memory) {
        return "1";
    }

    function userCollateral(address, address) external pure returns (UserCollateral memory) {
        return UserCollateral({balance: 0, _reserved: 0});
    }

    function balanceOf(address account) external view returns (uint256) {
        return baseBalances[account];
    }

    function borrowBalanceOf(address) external pure returns (uint256) {
        return 0;
    }

    function supply(address, uint256) external pure {}

    function supplyTo(address, address, uint256) external pure {}

    function supplyFrom(address, address, address, uint256) external pure {}

    function withdraw(address, uint256) external pure {}

    function withdrawFrom(address src, address to, address asset, uint256 amount) external {
        require(asset == baseToken, "asset");
        require(baseBalances[src] >= amount, "insufficient");
        baseBalances[src] -= amount;
        IERC20(asset).transfer(to, amount);
    }

    function allow(address, bool) external pure {}

    function allowBySig(address, address, bool, uint256, uint256, uint8, bytes32, bytes32) external pure {}
}

contract AgentF_BundlerIntentGuardsTest is LocalTest {
    ERC20PermitMock internal permitToken;
    CompoundV3MigrationAdapter internal migrationAdapter;
    AgentFCompoundV3Mock internal compoundV3;

    function setUp() public override {
        super.setUp();

        permitToken = new ERC20PermitMock("Permit Token", "PT");
        migrationAdapter = new CompoundV3MigrationAdapter(address(bundler3));
        compoundV3 = new AgentFCompoundV3Mock(address(loanToken));
    }

    function testStolenAdapterPermitCannotMoveVictimFundsEvenWhenConsumed() public {
        uint256 privateKey = 0xA11CE;
        address victim = vm.addr(privateKey);
        address attacker = makeAddr("AgentF attacker");
        uint256 amount = 100 ether;

        deal(address(permitToken), victim, amount);

        bundle.push(_permit(permitToken, privateKey, address(generalAdapter1), amount, SIGNATURE_DEADLINE, false));
        bundle.push(
            _call(
                generalAdapter1,
                abi.encodeCall(GeneralAdapter1.erc20TransferFrom, (address(permitToken), attacker, amount)),
                true
            )
        );

        vm.prank(attacker);
        bundler3.multicall(bundle);

        assertEq(permitToken.balanceOf(victim), amount, "victim balance");
        assertEq(permitToken.balanceOf(attacker), 0, "attacker balance");
        assertEq(permitToken.allowance(victim, address(generalAdapter1)), amount, "consumed permit allowance");
    }

    function testMorphoCallbackCannotBeUsedWithoutPrecommittedReenterHash() public {
        Call[] memory attempted = new Call[](1);
        attempted[0] = _erc20Transfer(address(loanToken), makeAddr("AgentF receiver"), type(uint256).max, generalAdapter1);

        vm.prank(address(morpho));
        vm.expectRevert(ErrorsLib.IncorrectReenterHash.selector);
        generalAdapter1.onMorphoFlashLoan(0, abi.encode(attempted));
    }

    function testCalledContractCannotInventReenterBundleWithoutMatchingCallbackHash() public {
        AgentFReenterAttacker attacker = new AgentFReenterAttacker(bundler3);

        Call[] memory attempted = new Call[](1);
        attempted[0] = _erc20Transfer(address(loanToken), makeAddr("AgentF receiver"), type(uint256).max, generalAdapter1);
        attacker.setReenterBundle(attempted);

        bundle.push(_call(address(attacker), abi.encodeCall(AgentFReenterAttacker.attack, ())));

        vm.expectRevert(ErrorsLib.IncorrectReenterHash.selector);
        bundler3.multicall(bundle);
    }

    function testCompoundV3MigrationWithdrawSourceIsInitiatorNotVictim() public {
        address victim = makeAddr("AgentF victim");
        address attacker = makeAddr("AgentF attacker");
        uint256 amount = 100 ether;

        deal(address(loanToken), address(compoundV3), amount, true);
        compoundV3.setBaseBalance(victim, amount);

        bundle.push(
            _call(
                migrationAdapter,
                abi.encodeCall(
                    CompoundV3MigrationAdapter.compoundV3WithdrawFrom,
                    (address(compoundV3), address(loanToken), amount, attacker)
                )
            )
        );

        vm.prank(attacker);
        vm.expectRevert(ErrorsLib.ZeroAmount.selector);
        bundler3.multicall(bundle);

        assertEq(compoundV3.balanceOf(victim), amount, "victim compound balance");
        assertEq(loanToken.balanceOf(attacker), 0, "attacker token balance");
    }
}
