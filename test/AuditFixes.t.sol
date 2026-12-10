// SPDX-License-Identifier: MIT
pragma solidity 0.8.37;

import {IPaymentRouter} from "../src/interfaces/IPaymentRouter.sol";
import {IPermit2} from "../src/interfaces/IPermit2.sol";
import {MockPermit2} from "./helpers/MockPermit2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PaymentRouter} from "../src/PaymentRouter.sol";
import {Harness} from "./helpers/Harness.sol";
import {MockRouter} from "./helpers/MockRouter.sol";
import {MockERC20} from "./helpers/MockERC20.sol";

/// @dev Burns 1% of every transfer, like a fee-on-transfer token.
contract FeeOnTransferToken is MockERC20 {
    constructor() MockERC20("Taxed", "TAX", 18) {}

    function _transfer(address from, address to, uint256 amount) internal override {
        uint256 burned = amount / 100;
        super._transfer(from, to, amount - burned);
        if (burned > 0) super._transfer(from, address(0xdead), burned);
    }
}

/// @dev Regressions for the December 2026 audit findings
///      (playriglabs/smartcontract-audit). One section per finding, named by its ID.
contract AuditFixesTest is Harness {
    bytes32 internal constant INTENT = keccak256("intent-audit");

    function setUp() public override {
        super.setUp();
        usdc.mint(address(dex), 1_000_000e6);
        vm.deal(customer, 100 ether);
    }

    // ------------------------------------------------------------------
    // M-01: payEth must not leave the unspent native in the DEX router
    // ------------------------------------------------------------------

    function test_M01_route_that_keeps_native_reverts() public {
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);
        // SwapRouter02 without `refundETH`: the unspent 0.25 ETH stays in the DEX.
        bytes memory route = abi.encodeWithSelector(
            MockRouter.swapFromETHKeepRemainder.selector, address(usdc), 100e6, address(router), 0.25 ether
        );

        vm.prank(customer);
        vm.expectRevert(PaymentRouter.NativeLeftInRouter.selector);
        router.payEth{value: 1 ether}(o, sig, address(dex), route, new address[](0));

        assertFalse(router.consumed(INTENT), "the intent stays open for a correct route");
    }

    function test_M01_route_that_hands_native_back_settles_and_refunds_payer() public {
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);
        uint256 before = customer.balance;
        uint256 dexBefore = address(dex).balance;

        vm.prank(customer);
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapDataWithRefund(100e6, 0.25 ether), new address[](0));

        assertEq(before - customer.balance, 0.75 ether, "the payer got the unspent native back");
        assertEq(address(dex).balance, dexBefore, "nothing left in the DEX router");
        assertEq(usdc.balanceOf(merchant), 99e6);
    }

    function test_M01_native_already_in_the_dex_router_is_not_blamed_on_the_payment() public {
        // Someone else's leftover sitting in the DEX before this call is not this
        // payment's doing; only growth during the call is.
        vm.deal(address(dex), 5 ether);
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);

        vm.prank(customer);
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapData(100e6), new address[](0));

        assertTrue(router.consumed(INTENT));
    }

    // ------------------------------------------------------------------
    // M-02: a revoked merchant Safe is refused with the registry off
    // ------------------------------------------------------------------

    function test_M02_revoked_safe_refused_while_registry_not_enforced() public {
        assertFalse(router.merchantRegistryEnforced());
        vm.prank(admin); // guardian
        router.revokeMerchantSafe(merchant);

        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);
        vm.prank(customer);
        vm.expectRevert(abi.encodeWithSelector(PaymentRouter.MerchantSafeIsRevoked.selector, merchant));
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapData(100e6), new address[](0));
    }

    function test_M02_revoked_safe_refused_while_registry_enforced() public {
        vm.startPrank(admin);
        router.grantRole(keccak256("REGISTRAR_ROLE"), admin);
        router.registerMerchantSafe(merchant);
        router.setMerchantRegistryEnforced(true);
        router.revokeMerchantSafe(merchant);
        vm.stopPrank();

        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);
        vm.prank(customer);
        vm.expectRevert(abi.encodeWithSelector(PaymentRouter.MerchantSafeIsRevoked.selector, merchant));
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapData(100e6), new address[](0));
    }

    function test_M02_reinstated_safe_is_paid_again() public {
        vm.startPrank(admin);
        router.revokeMerchantSafe(merchant);
        router.reinstateMerchantSafe(merchant); // timelock, after investigation
        vm.stopPrank();

        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);
        vm.prank(customer);
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapData(100e6), new address[](0));
        assertEq(usdc.balanceOf(merchant), 99e6);
    }

    function test_M02_revoking_the_zero_address_is_refused() public {
        vm.prank(admin);
        vm.expectRevert(PaymentRouter.ZeroAddress.selector);
        router.revokeMerchantSafe(address(0));
    }

    // ------------------------------------------------------------------
    // L-02: a front-run Permit2 signature does not block the payment
    // ------------------------------------------------------------------

    function test_L02_payment_settles_after_the_permit_was_front_run() public {
        fund(address(weth), customer, 1 ether);
        IPermit2.PermitSingle memory p = buildPermit(address(weth), 1 ether, 3);
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);

        // Anyone replays the payer's signature first and burns the nonce.
        vm.prank(makeAddr("attacker"));
        permit2.permit(customer, p, "");

        vm.prank(customer);
        router.payERC20(o, encodePermit(p), sig, address(dex), ercSwapData(address(weth), 1 ether, 100e6), new address[](0));

        assertEq(usdc.balanceOf(merchant), 99e6, "the merchant is paid");
        assertEq(weth.balanceOf(customer), 0, "only the payer's own authorization was spent");
    }

    function test_L02_a_failed_permit_without_an_allowance_still_reverts() public {
        fund(address(weth), customer, 1 ether);
        IPermit2.PermitSingle memory p = buildPermit(address(weth), 1 ether, 3);
        p.sigDeadline = block.timestamp - 1; // the permit itself fails
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);

        vm.prank(customer);
        vm.expectRevert(MockPermit2.InsufficientAllowance.selector);
        router.payERC20(o, encodePermit(p), sig, address(dex), ercSwapData(address(weth), 1 ether, 100e6), new address[](0));
    }

    // ------------------------------------------------------------------
    // L-03: a zero-fee order never calls the fee recipient
    // ------------------------------------------------------------------

    function test_L03_zero_fee_order_makes_no_transfer_to_the_fee_recipient() public {
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 0, deadlineIn(3600));
        bytes memory sig = sign(o);

        vm.expectCall(address(usdc), abi.encodeCall(IERC20.transfer, (treasury, 0)), 0);
        vm.prank(customer);
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapData(100e6), new address[](0));

        assertEq(usdc.balanceOf(merchant), 100e6, "the merchant is paid whole");
        assertEq(usdc.balanceOf(treasury), 0);
    }

    function test_L03_a_fee_still_reaches_the_fee_recipient() public {
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);

        vm.prank(customer);
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapData(100e6), new address[](0));

        assertEq(usdc.balanceOf(treasury), 1e6);
    }

    // ------------------------------------------------------------------
    // I-01: emergency readiness
    // ------------------------------------------------------------------

    function test_I01_guardian_cannot_renounce() public {
        bytes32 guardianRole = keccak256("GUARDIAN_ROLE");
        vm.prank(admin);
        vm.expectRevert(PaymentRouter.GuardianCannotRenounce.selector);
        router.renounceRole(guardianRole, admin);
        assertTrue(router.hasRole(guardianRole, admin));
    }

    function test_I01_timelock_can_still_revoke_the_guardian() public {
        bytes32 guardianRole = keccak256("GUARDIAN_ROLE");
        address second = makeAddr("guardian-safe");
        vm.startPrank(admin); // DEFAULT_ADMIN_ROLE = timelock stand-in
        router.grantRole(guardianRole, second);
        router.revokeRole(guardianRole, second);
        vm.stopPrank();
        assertFalse(router.hasRole(guardianRole, second));
    }

    function test_I01_other_roles_can_still_be_renounced() public {
        bytes32 configRole = keccak256("CONFIG_ROLE");
        vm.prank(admin);
        router.renounceRole(configRole, admin);
        assertFalse(router.hasRole(configRole, admin));
    }

    function test_I01_revoking_an_unregistered_safe_is_refused_while_enforced() public {
        address stranger = makeAddr("never-registered");
        vm.startPrank(admin);
        router.setMerchantRegistryEnforced(true);
        vm.expectRevert(abi.encodeWithSelector(PaymentRouter.MerchantSafeNotRegistered.selector, stranger));
        router.revokeMerchantSafe(stranger);
        vm.stopPrank();
    }

    function test_I01_a_second_guardian_can_pause() public {
        address second = makeAddr("guardian-safe");
        vm.prank(admin);
        router.grantRole(keccak256("GUARDIAN_ROLE"), second);
        vm.prank(second);
        router.pause();
        assertTrue(router.paused());
    }

    // ------------------------------------------------------------------
    // I-02: input accounting
    // ------------------------------------------------------------------

    function test_I02_refundTo_the_router_itself_is_refused() public {
        IPaymentRouter.Order memory o =
            makeOrder(INTENT, address(usdc), 100e6, 1e6, merchant, address(router), deadlineIn(3600));
        bytes memory sig = sign(o);
        vm.prank(customer);
        vm.expectRevert(PaymentRouter.InvalidOrder.selector);
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapData(100e6), new address[](0));
    }

    function test_I02_merchantSafe_the_router_itself_is_refused() public {
        IPaymentRouter.Order memory o =
            makeOrder(INTENT, address(usdc), 100e6, 1e6, address(router), customer, deadlineIn(3600));
        bytes memory sig = sign(o);
        vm.prank(customer);
        vm.expectRevert(PaymentRouter.InvalidOrder.selector);
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapData(100e6), new address[](0));
    }

    function test_I02_fee_on_transfer_input_approves_only_what_arrived() public {
        FeeOnTransferToken taxed = new FeeOnTransferToken();
        vm.prank(admin);
        router.addInputAsset(address(taxed));
        // Someone else's dust already in the router must not pay for this swap.
        taxed.mint(address(router), 0.5 ether);
        fund(address(taxed), customer, 1 ether);

        IPermit2.PermitSingle memory p = buildPermit(address(taxed), 1 ether, 3);
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);
        uint256 arrived = 0.99 ether; // 1% burned on the pull

        vm.expectCall(address(taxed), abi.encodeCall(IERC20.approve, (address(dex), arrived)));
        vm.prank(customer);
        router.payERC20(o, encodePermit(p), sig, address(dex), ercSwapData(address(taxed), arrived, 100e6), new address[](0));

        assertEq(taxed.balanceOf(address(router)), 0.5 ether, "the dust was not spent");
        assertEq(usdc.balanceOf(merchant), 99e6);
    }

    function test_I02_a_route_that_pulls_the_permit_amount_from_a_taxed_input_reverts() public {
        FeeOnTransferToken taxed = new FeeOnTransferToken();
        vm.prank(admin);
        router.addInputAsset(address(taxed));
        taxed.mint(address(router), 0.5 ether);
        fund(address(taxed), customer, 1 ether);

        IPermit2.PermitSingle memory p = buildPermit(address(taxed), 1 ether, 3);
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);

        vm.prank(customer);
        vm.expectRevert("ERC20: insufficient allowance");
        router.payERC20(o, encodePermit(p), sig, address(dex), ercSwapData(address(taxed), 1 ether, 100e6), new address[](0));
    }

    // ------------------------------------------------------------------
    // I-03: the guardian delists at once; only the timelock adds
    // ------------------------------------------------------------------

    function _guardianOnly() internal returns (address g) {
        g = makeAddr("guardian-only");
        vm.prank(admin);
        router.grantRole(keccak256("GUARDIAN_ROLE"), g);
    }

    function test_I03_guardian_removes_a_router_and_payments_through_it_stop() public {
        address g = _guardianOnly();
        vm.prank(g);
        router.removeRouter(address(dex));
        assertFalse(router.isRouterWhitelisted(address(dex)));

        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);
        vm.prank(customer);
        vm.expectRevert(abi.encodeWithSelector(PaymentRouter.RouterNotWhitelisted.selector, address(dex)));
        router.payEth{value: 1 ether}(o, sig, address(dex), ethSwapData(100e6), new address[](0));
    }

    function test_I03_guardian_removes_input_and_settlement_assets() public {
        address g = _guardianOnly();
        vm.startPrank(g);
        router.removeInputAsset(address(weth));
        router.removeSettlementAsset(address(usdc));
        vm.stopPrank();
        assertFalse(router.isInputAssetWhitelisted(address(weth)));
        assertFalse(router.isSettlementAssetWhitelisted(address(usdc)));
    }

    function test_I03_guardian_cannot_add() public {
        address g = _guardianOnly();
        bytes32 configRole = keccak256("CONFIG_ROLE");
        bytes memory denied = abi.encodeWithSignature(
            "AccessControlUnauthorizedAccount(address,bytes32)", g, configRole
        );
        vm.startPrank(g);
        vm.expectRevert(denied);
        router.addRouter(makeAddr("new-dex"));
        vm.expectRevert(denied);
        router.addInputAsset(makeAddr("new-asset"));
        vm.expectRevert(denied);
        router.addSettlementAsset(makeAddr("new-settlement"));
        vm.stopPrank();
    }

    function test_I03_a_stranger_cannot_remove() public {
        address nobody = makeAddr("nobody");
        vm.prank(nobody);
        vm.expectRevert(PaymentRouter.NotGuardianOrConfig.selector);
        router.removeSettlementAsset(address(usdc));
    }

    // ------------------------------------------------------------------
    // M-03: intermediate tokens a route hands back go to refundTo
    // ------------------------------------------------------------------

    event ResidueRefunded(
        bytes32 indexed intentId, address indexed asset, address indexed to, uint256 amount
    );

    function _viaIntermediate(MockERC20 mid, address input, uint256 inputAmount, uint256 leftover)
        internal
        returns (bytes memory)
    {
        mid.mint(address(dex), leftover);
        return abi.encodeWithSelector(
            MockRouter.swapViaIntermediate.selector,
            input,
            inputAmount,
            address(mid),
            leftover,
            address(usdc),
            100e6,
            address(router)
        );
    }

    function _only(address token) internal pure returns (address[] memory list) {
        list = new address[](1);
        list[0] = token;
    }

    function test_M03_payEth_intermediate_surplus_reaches_refundTo() public {
        MockERC20 cbBTC = new MockERC20("cbBTC", "cbBTC", 8);
        bytes memory route = _viaIntermediate(cbBTC, address(0), 0, 706);
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);

        vm.expectEmit(true, true, true, true, address(router));
        emit ResidueRefunded(INTENT, address(cbBTC), customer, 706);
        vm.prank(customer);
        router.payEth{value: 1 ether}(o, sig, address(dex), route, _only(address(cbBTC)));

        assertEq(cbBTC.balanceOf(customer), 706);
        assertEq(cbBTC.balanceOf(address(router)), 0, "nothing rests");
    }

    function test_M03_payERC20_intermediate_surplus_reaches_refundTo() public {
        MockERC20 cbBTC = new MockERC20("cbBTC", "cbBTC", 8);
        fund(address(weth), customer, 1 ether);
        IPermit2.PermitSingle memory p = buildPermit(address(weth), 1 ether, 3);
        bytes memory route = _viaIntermediate(cbBTC, address(weth), 1 ether, 70_583);
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);

        vm.prank(customer);
        router.payERC20(o, encodePermit(p), sig, address(dex), route, _only(address(cbBTC)));

        assertEq(cbBTC.balanceOf(customer), 70_583);
        assertEq(cbBTC.balanceOf(address(router)), 0);
        assertEq(usdc.balanceOf(merchant), 99e6);
    }

    function test_M03_dust_already_held_is_not_handed_out() public {
        MockERC20 cbBTC = new MockERC20("cbBTC", "cbBTC", 8);
        cbBTC.mint(address(router), 5_000); // someone's donation
        bytes memory route = _viaIntermediate(cbBTC, address(0), 0, 706);
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);

        vm.prank(customer);
        router.payEth{value: 1 ether}(o, sig, address(dex), route, _only(address(cbBTC)));

        assertEq(cbBTC.balanceOf(customer), 706, "only this payment's surplus");
        assertEq(cbBTC.balanceOf(address(router)), 5_000);
    }

    function test_M03_listing_the_settlement_token_or_a_duplicate_moves_nothing_extra() public {
        MockERC20 cbBTC = new MockERC20("cbBTC", "cbBTC", 8);
        bytes memory route = _viaIntermediate(cbBTC, address(0), 0, 706);
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);
        address[] memory list = new address[](3);
        list[0] = address(cbBTC);
        list[1] = address(cbBTC);
        list[2] = address(usdc);

        vm.prank(customer);
        router.payEth{value: 1 ether}(o, sig, address(dex), route, list);

        assertEq(cbBTC.balanceOf(customer), 706);
        assertEq(usdc.balanceOf(merchant), 99e6, "the merchant is paid whole");
        assertEq(usdc.balanceOf(treasury), 1e6);
    }

    function test_M03_an_empty_list_leaves_the_surplus_as_before() public {
        // The submitter can only leave a token out; it can never redirect one.
        MockERC20 cbBTC = new MockERC20("cbBTC", "cbBTC", 8);
        bytes memory route = _viaIntermediate(cbBTC, address(0), 0, 706);
        IPaymentRouter.Order memory o = order(INTENT, 100e6, 1e6, deadlineIn(3600));
        bytes memory sig = sign(o);

        vm.prank(customer);
        router.payEth{value: 1 ether}(o, sig, address(dex), route, new address[](0));

        assertEq(cbBTC.balanceOf(address(router)), 706);
    }

    // ------------------------------------------------------------------
    // Redeploy: the constructor sets the whole whitelist
    // ------------------------------------------------------------------

    function test_constructor_whitelists_routers_and_input_assets() public {
        address[] memory settlement = _only(address(usdc));
        address[] memory routers = new address[](2);
        routers[0] = address(dex);
        routers[1] = makeAddr("kyber");
        address[] memory inputs = new address[](2);
        inputs[0] = address(weth);
        inputs[1] = address(usdc);

        PaymentRouter fresh = new PaymentRouter({
            timelock: admin,
            guardian: admin,
            feeRecipient_: treasury,
            signer_: signerAddr,
            settlementAssets: settlement,
            routers: routers,
            inputAssets: inputs,
            permit2_: address(permit2)
        });

        assertTrue(fresh.isRouterWhitelisted(address(dex)));
        assertTrue(fresh.isRouterWhitelisted(routers[1]));
        assertTrue(fresh.isInputAssetWhitelisted(address(weth)));
        assertTrue(fresh.isInputAssetWhitelisted(address(usdc)));
        assertTrue(fresh.isSettlementAssetWhitelisted(address(usdc)));
        assertEq(fresh.VERSION(), "2.0.0");
    }

    function test_constructor_refuses_a_zero_router_or_input_asset() public {
        address[] memory settlement = _only(address(usdc));
        address[] memory zero = new address[](1);

        vm.expectRevert(PaymentRouter.ZeroAddress.selector);
        new PaymentRouter(admin, admin, treasury, signerAddr, settlement, zero, new address[](0), address(permit2));
        vm.expectRevert(PaymentRouter.ZeroAddress.selector);
        new PaymentRouter(admin, admin, treasury, signerAddr, settlement, new address[](0), zero, address(permit2));
    }
}
