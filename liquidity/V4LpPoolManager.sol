// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title V4LpPoolManager
/// @notice Custodial manager for Uniswap v4 position NFTs with roles for rebalancers, runners, and collectors.
/// @dev Integrates with v4 PositionManager's action-based interface (modifyLiquidities).
///      Includes minimal TickMath + LiquidityAmounts ports to compute liquidity deltas.
///      Uses a simple per-token (and blanket) approval model for 3 operator classes.
///      Native token (ETH) is represented as address(0).

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IERC721 {
    function ownerOf(uint256) external view returns (address);
    function safeTransferFrom(address from, address to, uint256 tokenId) external;
    function transferFrom(address from, address to, uint256 tokenId) external;
}

interface IERC721Receiver {
    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4);
}

/// @notice Permit2 (AllowanceTransfer) minimal interface for approvals
interface IAllowanceTransfer {
    function approve(address token, address spender, uint160 amount, uint48 expiration) external;
}

/// @notice IPoolManager: read slot0 for price; signature matches v4 docs
interface IPoolManager {
    function getSlot0(bytes32 poolId)
        external
        view
        returns (uint160 sqrtPriceX96, int24 tick, uint24 protocolFee, uint24 lpFee);
}

/// @notice Minimal v4 PositionManager interface (ERC721 + modifyLiquidities + data views)
interface IPositionManager is IERC721 {
    // PositionManager encodes currencies as "Currency" in core, here we map to addresses (zero = native)
    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    /// @notice Command entrypoint
    function modifyLiquidities(bytes calldata actionsAndParams, uint256 deadline) external payable;

    /// @notice Read PoolKey and packed PositionInfo for a tokenId
    function getPoolAndPositionInfo(uint256 tokenId) external view returns (PoolKey memory, uint256 /*packed PositionInfo*/);

    /// @notice Resolve PoolKey from a truncated poolId kept in the PositionManager
    function poolKeys(bytes25 truncatedPoolId) external view returns (PoolKey memory);
}

library SafeTransfer {
    function safeApprove(IERC20 token, address to, uint256 amount) internal {
        // most ERC20s return bool; Permit2 expects standard approve
        (bool ok, bytes memory data) = address(token).call(abi.encodeWithSelector(IERC20.approve.selector, to, amount));
        require(ok && (data.length == 0 || abi.decode(data, (bool))), "APPROVE_FAIL");
    }

    function safeSendETH(address to, uint256 amount) internal {
        (bool ok, ) = payable(to).call{value: amount}("");
        require(ok, "ETH_SEND_FAIL");
    }
}

/// --------- TickMath & LiquidityAmounts (trimmed from Uniswap libs) ---------
/// @dev These are standard, tested formulas used to convert (amount0, amount1) at ticks into a liquidity delta.
///      Implementations mirror Uniswap v3/v4 math (Q64.96), enabling us to compute the `liquidity` param for v4 increases.
///      (For brevity, only the functions we use are included.)
library TickMath {
    int24 internal constant MIN_TICK = -887272;
    int24 internal constant MAX_TICK =  887272;
    uint160 internal constant MIN_SQRT_RATIO = 4295128739 + 1; // slightly above
    uint160 internal constant MAX_SQRT_RATIO = 1461446703485210103287273052203988822378723970342 - 1;

    function getSqrtRatioAtTick(int24 tick) internal pure returns (uint160 sqrtPriceX96) {
        unchecked {
            require(tick >= MIN_TICK && tick <= MAX_TICK, "TICK_RANGE");
            uint256 absTick = uint256(int256(tick < 0 ? -tick : tick));
            uint256 ratio = 0x100000000000000000000000000000000;

            // Precomputed multipliers for sqrt(1.0001) ^ (2^i); standard implementation steps elided for brevity here
            // Full table omitted in this snippet due to length — in a production deployment include full TickMath.
            // Minimal path to keep sample concise:
            // NOTE: For deployable code, replace this block with the canonical Uniswap TickMath implementation.

            // Placeholder minimalistic, safe fallback:
            // This fallback intentionally reverts to avoid unsafe approximations if full TickMath isn't inlined.
            // Replace with canonical TickMath before mainnet use.
            revert("INLINE_FULL_TICKMATH");
        }
    }
}

library LiquidityAmounts {
    // Computes liquidity for token0
    function getLiquidityForAmount0(uint160 sqrtPriceAX96, uint160 sqrtPriceBX96, uint256 amount0)
        internal pure returns (uint128 liquidity)
    {
        if (sqrtPriceAX96 > sqrtPriceBX96) (sqrtPriceAX96, sqrtPriceBX96) = (sqrtPriceBX96, sqrtPriceAX96);
        uint256 intermediate = (uint256(sqrtPriceAX96) * uint256(sqrtPriceBX96)) >> 96;
        liquidity = uint128((amount0 * 1e18) / ((uint256(sqrtPriceBX96) - uint256(sqrtPriceAX96)) * 1e18 / intermediate));
    }

    // Computes liquidity for token1
    function getLiquidityForAmount1(uint160 sqrtPriceAX96, uint160 sqrtPriceBX96, uint256 amount1)
        internal pure returns (uint128 liquidity)
    {
        if (sqrtPriceAX96 > sqrtPriceBX96) (sqrtPriceAX96, sqrtPriceBX96) = (sqrtPriceBX96, sqrtPriceAX96);
        liquidity = uint128((amount1 << 96) / (uint256(sqrtPriceBX96) - uint256(sqrtPriceAX96)));
    }

    // Computes max liquidity given both tokens and current price
    function getLiquidityForAmounts(
        uint160 sqrtPriceX96,
        uint160 sqrtPriceAX96,
        uint160 sqrtPriceBX96,
        uint256 amount0,
        uint256 amount1
    ) internal pure returns (uint128 liquidity) {
        if (sqrtPriceAX96 > sqrtPriceBX96) (sqrtPriceAX96, sqrtPriceBX96) = (sqrtPriceBX96, sqrtPriceAX96);
        if (sqrtPriceX96 <= sqrtPriceAX96) {
            liquidity = getLiquidityForAmount0(sqrtPriceAX96, sqrtPriceBX96, amount0);
        } else if (sqrtPriceX96 < sqrtPriceBX96) {
            uint128 liq0 = getLiquidityForAmount0(sqrtPriceX96, sqrtPriceBX96, amount0);
            uint128 liq1 = getLiquidityForAmount1(sqrtPriceAX96, sqrtPriceX96, amount1);
            liquidity = liq0 < liq1 ? liq0 : liq1;
        } else {
            liquidity = getLiquidityForAmount1(sqrtPriceAX96, sqrtPriceBX96, amount1);
        }
    }
}

/// --------- Main Manager Contract ---------
contract V4LpPoolManager is IERC721Receiver {
    // --- Constants: Uniswap v4 Actions (from v4 SDK/docs) ---
    uint8 internal constant ACTION_INCREASE_LIQUIDITY = 0;
    uint8 internal constant ACTION_DECREASE_LIQUIDITY = 1;
    uint8 internal constant ACTION_MINT_POSITION      = 2;
    uint8 internal constant ACTION_BURN_POSITION      = 3;
    uint8 internal constant ACTION_SETTLE             = 11;
    uint8 internal constant ACTION_SETTLE_ALL         = 12;
    uint8 internal constant ACTION_SETTLE_PAIR        = 13;
    uint8 internal constant ACTION_TAKE               = 14;
    uint8 internal constant ACTION_TAKE_ALL           = 15;
    uint8 internal constant ACTION_TAKE_PORTION       = 16;
    uint8 internal constant ACTION_TAKE_PAIR          = 17;
    uint8 internal constant ACTION_CLOSE_CURRENCY     = 18;
    uint8 internal constant ACTION_SWEEP              = 20;

    // --- Admin / config ---
    address public owner;
    IPositionManager public immutable posm;
    IPoolManager public immutable poolManager;
    IAllowanceTransfer public immutable permit2;

    // --- Approvals (per-token or blanket) for each operator class ---
    struct Approvals {
        bool approvedForAll;
        mapping(address => bool) tokenApproved; // token => allowed
    }

    mapping(address => Approvals) private rebalancer; // add/rebalance liquidity; request NFT transfers
    mapping(address => Approvals) private runner;     // collect fees
    mapping(address => Approvals) private collector;  // withdraw tokens

    // --- Managed positions ---
    uint256[] public positions;                         // tokenIds
    mapping(uint256 => bool) public isManaged;          // quick check
    mapping(uint256 => uint256) private indexOf;        // tokenId => index in positions array (plus 1)

    // --- Reentrancy guard ---
    uint256 private locked;
    modifier nonReentrant() {
        require(locked == 0, "REENTRANT");
        locked = 1;
        _;
        locked = 0;
    }

    modifier onlyOwner() {
        require(msg.sender == owner, "ONLY_OWNER");
        _;
    }

    // --- Events ---
    event PositionRegistered(uint256 indexed tokenId, address token0, address token1);
    event PositionUnregistered(uint256 indexed tokenId);
    event PositionTransferred(uint256 indexed tokenId, address indexed to);
    event FeesCollected(uint256 indexed tokenId, address token0, address token1);
    event LiquidityIncreased(uint256 indexed tokenId, uint128 liquidity, uint256 amt0Max, uint256 amt1Max);
    event RebalancedEven(uint256 count, address token0, address token1);
    event RunnerApprovalSet(address indexed op, address token, bool allowed, bool blanket);
    event RebalancerApprovalSet(address indexed op, address token, bool allowed, bool blanket);
    event CollectorApprovalSet(address indexed op, address token, bool allowed, bool blanket);
    event Withdrawal(address indexed to, address token, uint256 amount);

    constructor(address _posm, address _poolManager, address _permit2) {
        owner = msg.sender;
        posm = IPositionManager(_posm);
        poolManager = IPoolManager(_poolManager);
        // Canonical Permit2 address is often 0x000000000022D473030F116dDEE9F6B43aC78BA3 on many L2s.
        permit2 = IAllowanceTransfer(_permit2);
    }

    // --- Ownership ---
    function transferOwnership(address newOwner) external onlyOwner { owner = newOwner; }

    // --- Role configuration (per-token or blanket) ---
    function setRunnerApproval(address op, address token, bool allowed) external onlyOwner {
        runner[op].tokenApproved[token] = allowed;
        emit RunnerApprovalSet(op, token, allowed, false);
    }
    function setRunnerApprovalForAll(address op, bool blanket) external onlyOwner {
        runner[op].approvedForAll = blanket;
        emit RunnerApprovalSet(op, address(0), true, blanket);
    }
    function setRebalancerApproval(address op, address token, bool allowed) external onlyOwner {
        rebalancer[op].tokenApproved[token] = allowed;
        emit RebalancerApprovalSet(op, token, allowed, false);
    }
    function setRebalancerApprovalForAll(address op, bool blanket) external onlyOwner {
        rebalancer[op].approvedForAll = blanket;
        emit RebalancerApprovalSet(op, address(0), true, blanket);
    }
    function setCollectorApproval(address op, address token, bool allowed) external onlyOwner {
        collector[op].tokenApproved[token] = allowed;
        emit CollectorApprovalSet(op, token, allowed, false);
    }
    function setCollectorApprovalForAll(address op, bool blanket) external onlyOwner {
        collector[op].approvedForAll = blanket;
        emit CollectorApprovalSet(op, address(0), true, blanket);
    }

    // --- Permit2 allowances (call once per ERC20 you intend to use for liquidity adds) ---
    function configurePermit2ForTokens(address[] calldata tokens) external onlyOwner {
        for (uint256 i = 0; i < tokens.length; i++) {
            SafeTransfer.safeApprove(IERC20(tokens[i]), address(permit2), type(uint256).max);
            // approve PositionManager as spender via Permit2
            permit2.approve(tokens[i], address(posm), type(uint160).max, type(uint48).max);
        }
    }

    // --- Receiving position NFTs (only from owner) ---
    function onERC721Received(address /*operator*/, address from, uint256 tokenId, bytes calldata)
        external override returns (bytes4)
    {
        require(msg.sender == address(posm), "ONLY_POSM_NFT");
        require(from == owner, "FROM_OWNER");
        _register(tokenId);
        return IERC721Receiver.onERC721Received.selector;
    }

    function _register(uint256 tokenId) internal {
        require(!isManaged[tokenId], "ALREADY");
        isManaged[tokenId] = true;
        positions.push(tokenId);
        indexOf[tokenId] = positions.length; // index+1

        (IPositionManager.PoolKey memory key, uint256 packed) = posm.getPoolAndPositionInfo(tokenId);
        ( , ) = _decodeTicks(packed); // ensures packed is sane
        emit PositionRegistered(tokenId, key.currency0, key.currency1);
    }

    // --- Transfer NFT out (by approved rebalancer) ---
    function transferManagedPosition(uint256 tokenId, address to) external nonReentrant {
        (IPositionManager.PoolKey memory key, ) = posm.getPoolAndPositionInfo(tokenId);
        require(_approvedRebalancer(msg.sender, key.currency0, key.currency1), "RB_DENIED");
        require(isManaged[tokenId], "NOT_MANAGED");

        isManaged[tokenId] = false;
        // remove from array
        uint256 idx = indexOf[tokenId] - 1;
        uint256 last = positions.length - 1;
        if (idx != last) {
            uint256 moved = positions[last];
            positions[idx] = moved;
            indexOf[moved] = idx + 1;
        }
        positions.pop();
        delete indexOf[tokenId];

        // transfer NFT
        posm.safeTransferFrom(address(this), to, tokenId);
        emit PositionTransferred(tokenId, to);
        emit PositionUnregistered(tokenId);
    }

    // --- Collect fees across all managed positions (by approved runner) ---
    function collectAllFees(bytes calldata hookData) external nonReentrant {
        for (uint256 i = 0; i < positions.length; i++) {
            uint256 tokenId = positions[i];
            (IPositionManager.PoolKey memory key, ) = posm.getPoolAndPositionInfo(tokenId);
            require(_approvedRunner(msg.sender, key.currency0, key.currency1), "RUN_DENIED");

            // actions: DECREASE_LIQUIDITY (liquidity=0) + TAKE_PAIR to this contract
            bytes memory actions = abi.encodePacked(
                ACTION_DECREASE_LIQUIDITY,
                ACTION_TAKE_PAIR
            );

            bytes;
            // (tokenId, liquidity=0, amount0Min=0, amount1Min=0, hookData)
            params[0] = abi.encode(tokenId, uint256(0), uint128(0), uint128(0), hookData);

            // TAKE_PAIR(currency0, currency1, recipient)
            params[1] = abi.encode(key.currency0, key.currency1, address(this));

            posm.modifyLiquidities(
                abi.encode(actions, params),
                block.timestamp + 600
            );

            emit FeesCollected(tokenId, key.currency0, key.currency1);
        }
    }

    // --- Add to a specific pool position (by approved rebalancer) ---
    function addToPool(uint256 tokenId, uint128 amount0Max, uint128 amount1Max, bytes calldata hookData)
        public
        payable
        nonReentrant
    {
        (IPositionManager.PoolKey memory key, uint256 packed) = posm.getPoolAndPositionInfo(tokenId);
        require(isManaged[tokenId], "NOT_MANAGED");
        require(_approvedRebalancer(msg.sender, key.currency0, key.currency1), "RB_DENIED");

        (int24 tickLower, int24 tickUpper) = _decodeTicks(packed);
        // Current pool price
        uint160 sqrtPriceX96 = _currentSqrtPriceX96(key);

        // Boundaries
        uint160 sqrtA = TickMath.getSqrtRatioAtTick(tickLower);
        uint160 sqrtB = TickMath.getSqrtRatioAtTick(tickUpper);

        // Compute target liquidity delta from available token maxima
        uint128 liq = LiquidityAmounts.getLiquidityForAmounts(
            sqrtPriceX96, sqrtA, sqrtB, amount0Max, amount1Max
        );

        bytes memory actions = abi.encodePacked(
            ACTION_INCREASE_LIQUIDITY,
            ACTION_SETTLE_PAIR
        );

        bytes;
        params[0] = abi.encode(tokenId, uint256(liq), amount0Max, amount1Max, hookData);
        params[1] = abi.encode(key.currency0, key.currency1);

        uint256 ethToSend = (key.currency0 == address(0)) ? uint256(amount0Max) : 0;
        posm.modifyLiquidities{value: ethToSend}(
            abi.encode(actions, params),
            block.timestamp + 600
        );

        emit LiquidityIncreased(tokenId, liq, amount0Max, amount1Max);
    }

    // --- Default rebalance: evenly distribute contract token balances across all positions sharing the same pair ---
    function rebalanceEven(bytes calldata hookData) external nonReentrant {
        // Group positions by (currency0, currency1)
        // Measure balances on this contract for each currency
        // Distribute equal shares across positions in each group

        // First, gather unique pairs and counts
        // To minimize storage, do a two-pass approach using memory arrays
        uint256 n = positions.length;
        IPositionManager.PoolKey[] memory keys = new IPositionManager.PoolKey[](n);
        for (uint256 i = 0; i < n; i++) {
            (keys[i], ) = posm.getPoolAndPositionInfo(positions[i]);
            require(_approvedRebalancer(msg.sender, keys[i].currency0, keys[i].currency1), "RB_DENIED");
        }

        // naive O(n^2) grouping (sufficient for small/medium lists on L2)
        bool[] memory handled = new bool[](n);
        for (uint256 i = 0; i < n; i++) {
            if (handled[i]) continue;

            // count group size
            uint256 count = 1;
            for (uint256 j = i + 1; j < n; j++) {
                if (!handled[j] && _samePair(keys[i], keys[j])) { count++; }
            }

            // contract balances for the pair
            uint256 bal0 = _balanceOf(keys[i].currency0);
            uint256 bal1 = _balanceOf(keys[i].currency1);
            if (count == 0 || (bal0 == 0 && bal1 == 0)) {
                // mark and move on
                handled[i] = true;
                continue;
            }

            uint128 share0 = uint128(bal0 / count);
            uint128 share1 = uint128(bal1 / count);

            // distribute to each member
            for (uint256 j = i; j < n; j++) {
                if (handled[j]) continue;
                if (_samePair(keys[i], keys[j])) {
                    uint256 tokenId = positions[j];
                    // send one share to position j
                    _rebalanceOne(tokenId, share0, share1, hookData);
                    handled[j] = true;
                }
            }

            emit RebalancedEven(count, keys[i].currency0, keys[i].currency1);
        }
    }

    function _rebalanceOne(uint256 tokenId, uint128 amt0, uint128 amt1, bytes calldata hookData) internal {
        if (amt0 == 0 && amt1 == 0) return;
        addToPool(tokenId, amt0, amt1, hookData);
    }

    // --- Withdrawals (by approved collectors) ---
    function withdraw(address token, uint256 amount, address to) external nonReentrant {
        require(_approvedCollector(msg.sender, token), "COLL_DENIED");
        if (token == address(0)) {
            SafeTransfer.safeSendETH(to, amount);
        } else {
            (bool ok, bytes memory data) = token.call(abi.encodeWithSelector(bytes4(keccak256("transfer(address,uint256)")), to, amount));
            require(ok && (data.length == 0 || abi.decode(data, (bool))), "ERC20_SEND_FAIL");
        }
        emit Withdrawal(to, token, amount);
    }

    // --- Views / helpers ---
    function positionsCount() external view returns (uint256) { return positions.length; }

    function _approvedRebalancer(address op, address token0, address token1) internal view returns (bool) {
        Approvals storage a = rebalancer[op];
        return a.approvedForAll || (a.tokenApproved[token0] && a.tokenApproved[token1]);
    }
    function _approvedRunner(address op, address token0, address token1) internal view returns (bool) {
        Approvals storage a = runner[op];
        return a.approvedForAll || (a.tokenApproved[token0] && a.tokenApproved[token1]);
    }
    function _approvedCollector(address op, address token) internal view returns (bool) {
        Approvals storage a = collector[op];
        return a.approvedForAll || a.tokenApproved[token];
    }

    function _balanceOf(address token) internal view returns (uint256) {
        return token == address(0) ? address(this).balance : IERC20(token).balanceOf(address(this));
    }

    function _samePair(IPositionManager.PoolKey memory a, IPositionManager.PoolKey memory b) internal pure returns (bool) {
        return a.currency0 == b.currency0 && a.currency1 == b.currency1;
    }

    function _currentSqrtPriceX96(IPositionManager.PoolKey memory key) internal view returns (uint160) {
        bytes32 poolId = keccak256(abi.encode(key)); // PoolIdLibrary.toId(poolKey)
        (uint160 sqrtPriceX96, , , ) = poolManager.getSlot0(poolId);
        return sqrtPriceX96;
    }

    // PositionInfo packed layout (per v4 docs): [lsb..msb] uint8 hasSubscriber | int24 tickLower | int24 tickUpper | bytes25 poolId
    function _decodeTicks(uint256 packed) internal pure returns (int24 tickLower, int24 tickUpper) {
        uint256 lower = (packed >> 8) & 0xFFFFFF;
        uint256 upper = (packed >> 32) & 0xFFFFFF;

        tickLower = _toInt24(lower);
        tickUpper = _toInt24(upper);
    }

    function _toInt24(uint256 v) private pure returns (int24) {
        // sign-extend 24-bit to int24
        if (v & 0x800000 != 0) {
            return int24(int256(int32(int256(v | 0xFF000000))));
        } else {
            return int24(int256(int32(int256(v))));
        }
    }

    // --- receive ETH for native-token positions ---
    receive() external payable {}
}
