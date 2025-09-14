# Revision Notes — V4LpPoolManager

*Aside:* *These notes reflect potential changes and design discussions. The current code is **unreviewed**, **untested**, and still **pre-experimental**.*

---

## Revision 1 — Approval Bookkeeping with Counters

### Motivation

The current `Approvals` struct only tracks a blanket flag and a mapping of approved tokens. While functional, it does not reveal how many tokens (or pools) are actually approved, making it difficult to audit permissions.

### Patch

```diff
 struct Approvals {
     bool approvedForAll;
     mapping(address => bool) tokenApproved;
+    uint256 tokenApprovalCount;   // number of per-token approvals
+    uint256 poolApprovalCount;    // optional if pool-level approvals are added
 }
 
 function setCollectorApproval(address op, address token, bool allowed) external onlyOwner {
-    collector[op].tokenApproved[token] = allowed;
-    emit CollectorApprovalSet(op, token, allowed, false);
+    bool prev = collector[op].tokenApproved[token];
+    collector[op].tokenApproved[token] = allowed;
+    if (!prev && allowed) collector[op].tokenApprovalCount++;
+    if (prev && !allowed) collector[op].tokenApprovalCount--;
+    emit CollectorApprovalSet(op, token, allowed, false);
 }
```

Apply the same increment/decrement logic in `setRebalancerApproval` and `setRunnerApproval`.

### Benefits

* Simple bookkeeping for auditing operator scope.
* Enables quick checks: if `tokenApprovalCount == 0` and `approvedForAll == false`, operator has no rights.

### Considerations

* Small gas overhead per approval update.
* Must ensure counters stay in sync with mapping truth.

---

## Revision 2 — Reverse Lookup Tables

### Motivation

The existing design supports operator→token lookups, but not the inverse. It is hard to ask “Who is approved for this token or pool?” without external indexing.

### Patch

```diff
+// reverse lookup sets
+using EnumerableSet for EnumerableSet.AddressSet;
+
+mapping(address => EnumerableSet.AddressSet) private collectorByToken;
+mapping(bytes32 => EnumerableSet.AddressSet) private rebalancerByPool;
+mapping(bytes32 => EnumerableSet.AddressSet) private runnerByPool;
 
 function setCollectorApproval(address op, address token, bool allowed) external onlyOwner {
     bool prev = collector[op].tokenApproved[token];
     collector[op].tokenApproved[token] = allowed;
     if (!prev && allowed) collector[op].tokenApprovalCount++;
     if (prev && !allowed) collector[op].tokenApprovalCount--;
+    if (allowed) {
+        collectorByToken[token].add(op);
+    } else {
+        collectorByToken[token].remove(op);
+    }
     emit CollectorApprovalSet(op, token, allowed, false);
 }
```

Update `setRebalancerApproval` and `setRunnerApproval` similarly, using `poolId = keccak256(abi.encode(token0, token1, fee, tickSpacing, hooks))` as the key.

### Benefits

* Direct on-chain introspection by token or pool.
* Easier auditing of who has rights to a given asset.
* Complements counters for full bookkeeping.

### Considerations

* Doubles the per-approval update work (forward and reverse).
* More storage usage.
* Must maintain strict consistency.

---

## Revision 3 — Rebalancers Can Also Register Pools

### Motivation

Today only the **owner** can register pools (by sending NFTs), while **rebalancers** can remove pools. Strategically, it makes sense to also allow rebalancers to add pools.

### Patch

```diff
 function onERC721Received(address /*operator*/, address from, uint256 tokenId, bytes calldata)
     external override returns (bytes4)
 {
-    require(msg.sender == address(posm), "ONLY_POSM_NFT");
-    require(from == owner, "FROM_OWNER");
-    _register(tokenId);
-    return IERC721Receiver.onERC721Received.selector;
+    require(msg.sender == address(posm), "ONLY_POSM_NFT");
+    if (from == owner) {
+        _register(tokenId);
+    } else {
+        (IPositionManager.PoolKey memory key, ) = posm.getPoolAndPositionInfo(tokenId);
+        require(_approvedRebalancer(from, key.currency0, key.currency1), "FROM_NOT_ALLOWED");
+        _register(tokenId);
+        emit PositionRegisteredByRebalancer(tokenId, from);
+    }
+    return IERC721Receiver.onERC721Received.selector;
 }
 
+event PositionRegisteredByRebalancer(uint256 indexed tokenId, address indexed rebalancer);
+
+function mintAndRegisterPool(bytes calldata actionsAndParams, uint256 deadline)
+    external
+    nonReentrant
+{
+    // only approved rebalancers can mint/register
+    posm.modifyLiquidities(actionsAndParams, deadline);
+    // NFT transfer from PositionManager triggers onERC721Received -> auto register
+}
```

### Benefits

* Full lifecycle for rebalancers (add + remove).
* Faster deployment of new pools.
* Cleaner autonomy for active liquidity strategies.

### Considerations

* Expands attack surface — require strict token gating for rebalancers.
* Owner may want veto/unregister ability.
* Must decide how funding flows into new pools (manager reserves vs. deposits).

---

## Alternatives

* Rely on **off-chain indexers** for bookkeeping instead of on-chain counters/sets.
* Use a **two-step process** where rebalancers propose new pools, and the owner confirms.
* Keep only counts (cheap) vs. full sets (heavier but more precise).

---

## Next Steps

* Confirm whether on-chain introspection is worth the gas/storage tradeoff.
* Decide if rebalancer-initiated pool adds should require owner confirmation.
* Prototype migrations for counters and reverse lookup so deployments can evolve gracefully.

---

*Aside:* *As with the base contract, these revisions are **unreviewed**, **untested**, and should be treated as **pre-experimental** sketches.*
