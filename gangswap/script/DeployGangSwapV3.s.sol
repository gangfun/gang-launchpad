// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {GangSwapV3Migrator} from "../src/v3/GangSwapV3Migrator.sol";
import {GangSwapV3Boost} from "../src/v3/GangSwapV3Boost.sol";
import {GangSwapV3Fees} from "../src/v3/GangSwapV3Fees.sol";
import {IGangSwapV2Factory} from "../src/v2/interfaces/IGangSwapV2.sol";

interface IRouterView {
    function factory() external view returns (address);
    function WETH() external view returns (address);
}

interface IBucketView {
    function operators(address account) external view returns (bool);
    function accruedQuote(address quote) external view returns (uint256);
}

interface IPadBucketView {
    function platformBucket() external view returns (address);
}

/// @notice Deploys the multi-quote GangSwap v3 set: GangSwapV3Migrator, GangSwapV3Boost, GangSwapV3Fees wired to a
///         fresh GangSwapV2Factory and GangSwapV2Router (WETH = chain WBNB). One deployment serves any eligible quote.
/// @dev    From gangswap/, after `forge clean`:
///           forge script script/DeployGangSwapV3.s.sol --rpc-url <rpc> --account <keystore> --broadcast
///           forge script script/DeployGangSwapV3.s.sol --rpc-url <rpc> --sig "check(address,address)" <migrator> <router>
///         Env: GANGSWAP_V3_OWNER (migrator owner), GANGSWAP_V3_FEE_BUCKET (SharedPlatformFeeBucket).
///         Optional: GANGSWAP_V3_WBNB (overrides chain WBNB for router.WETH), GANGSWAP_V3_PAD (verifies pad bucket).
contract DeployGangSwapV3 is Script {
    function run() external returns (address migrator, address boost, address fees, address factory, address router) {
        address owner = vm.envAddress("GANGSWAP_V3_OWNER");
        address wbnb = _wbnb();
        address bucket = vm.envAddress("GANGSWAP_V3_FEE_BUCKET");
        require(owner != address(0) && wbnb.code.length > 0 && bucket.code.length > 0, "bad env");

        _startBroadcast();
        (, address deployer,) = vm.readCallers();
        uint64 n = vm.getNonce(deployer);
        address mAddr = vm.computeCreateAddress(deployer, n);
        address bAddr = vm.computeCreateAddress(deployer, n + 1);
        address fAddr = vm.computeCreateAddress(deployer, n + 2);
        address facAddr = vm.computeCreateAddress(deployer, n + 3);

        migrator = address(new GangSwapV3Migrator(owner, facAddr, bAddr));
        boost = address(new GangSwapV3Boost(mAddr, facAddr));
        fees = address(new GangSwapV3Fees(facAddr, mAddr, bucket, bAddr));
        factory = deployCode("GangSwapV2Pair.sol:GangSwapV2Factory", abi.encode(mAddr, fAddr));
        router = deployCode("GangSwapV2Router.sol:GangSwapV2Router", abi.encode(factory, wbnb));
        vm.stopBroadcast();

        require(migrator == mAddr && boost == bAddr && fees == fAddr && factory == facAddr, "address prediction");
        check(migrator, router);

        console.log("GangSwapV3Migrator", migrator);
        console.log("GangSwapV3Boost   ", boost);
        console.log("GangSwapV3Fees    ", fees);
        console.log("GangSwapV2Factory ", factory);
        console.log("GangSwapV2Router  ", router);
    }

    function check(address migrator, address router) public view {
        GangSwapV3Migrator m = GangSwapV3Migrator(migrator);
        IGangSwapV2Factory factory = m.factory();
        address wbnb = _wbnb();
        address owner = m.owner();
        require(owner == vm.envAddress("GANGSWAP_V3_OWNER") && m.quote() == address(0), "migrator owner / multi-quote");
        require(block.chainid == 97 || owner.code.length > 0, "migrator owner has no code");
        require(m.wired(), "not wired");

        GangSwapV3Fees fees = GangSwapV3Fees(factory.fees());
        address bucket = address(fees.bucket());
        require(bucket == vm.envAddress("GANGSWAP_V3_FEE_BUCKET"), "fee bucket");
        string memory pad = vm.envOr("GANGSWAP_V3_PAD", string(""));
        if (bytes(pad).length > 0) {
            require(IPadBucketView(vm.parseAddress(pad)).platformBucket() == bucket, "pad fee bucket");
        }
        IBucketView(bucket).operators(address(fees));
        IBucketView(bucket).accruedQuote(wbnb);

        require(
            IRouterView(router).factory() == address(factory) && IRouterView(router).WETH() == wbnb, "router wiring"
        );
        bytes memory needle = abi.encodePacked(hex"7f", factory.INIT_CODE_PAIR_HASH());
        require(_count(router.code, needle) == 1, "router init code hash");
    }

    function _wbnb() private view returns (address) {
        if (block.chainid == 56) {
            return vm.envOr("GANGSWAP_V3_WBNB", 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
        }
        if (block.chainid == 97) {
            return vm.envOr("GANGSWAP_V3_WBNB", 0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd);
        }
        return vm.envAddress("GANGSWAP_V3_WBNB");
    }

    function _startBroadcast() private {
        uint256 pk = vm.envOr("DEPLOYER_PRIVATE_KEY", uint256(0));
        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();
    }

    function _count(bytes memory hay, bytes memory needle) private pure returns (uint256 n) {
        for (uint256 i; i + needle.length <= hay.length; i++) {
            uint256 j;
            while (j < needle.length && hay[i + j] == needle[j]) j++;
            if (j == needle.length) n++;
        }
    }
}
