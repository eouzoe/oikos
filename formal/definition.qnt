module oikos_definition {

  pure val MODULES: Set[{ name: str, layer: str, invariants: Set[str] }] = Set(
    { name: "apeiron-core", layer: "substrate", invariants: Set("I-001") },
    { name: "workspace-store", layer: "state", invariants: Set("I-001") },
    { name: "compute-fleet", layer: "compute", invariants: Set("I-002") },
    { name: "egress-plane", layer: "compute", invariants: Set("I-002", "I-003") },
    { name: "migration", layer: "state", invariants: Set("I-001") },
    { name: "effect-executor", layer: "kernel-edge", invariants: Set("I-002", "I-003") },
  )

  type Cap = { tenant: str, path_segments: Set[str], hosts: Set[str], ops: Set[str], ttl: int }
  type Effect = { id: str, cls: str, tenant: str, vref: int }
  type View = {
    tenant: str,
    parent: str,
    caps: Set[Cap],
    effects: Set[Effect],
    fired: Set[str],
    namespace: Set[str],
    status: str,
    drain: str,
    delta: Set[str],
    depth: int,
    effectsHash: str,
  }

  pure def effectsHashOf(effects: Set[Effect]): str =
    if (effects.size() == 0) ""
    else if (effects.size() == 1) "h1"
    else "h2"
  type Snapshot = {
    tenant: str,
    caps: Set[Cap],
    effects: Set[Effect],
    namespace: Set[str],
    status: str,
    delta: Set[str],
  }

  pure def capNarrows(child: Cap, parent: Cap): bool =
    child.tenant == parent.tenant
      and child.ops.forall(o => parent.ops.contains(o))
      and child.path_segments.forall(s => parent.path_segments.contains(s))
      and child.hosts.forall(h => parent.hosts.contains(h))
      and (parent.ttl == 0 or (child.ttl > 0 and child.ttl <= parent.ttl))

  pure def capsNarrow(childCaps: Set[Cap], parentCaps: Set[Cap]): bool =
    childCaps.forall(c => parentCaps.exists(p => capNarrows(c, p)))

  pure def cEffects(v: View): Set[Effect] =
    v.effects.filter(e => e.cls == "C")

  pure def i002(v: View): bool =
    v.status == "aborted" implies cEffects(v).forall(e => not(v.fired.contains(e.id)))

  pure def i003(views: str -> View): bool =
    views.keys().forall(k =>
      views.get(k).parent == "" or
        capsNarrow(views.get(k).caps, views.get(views.get(k).parent).caps))

  pure def i001(view: View, accessed: Set[str]): bool =
    accessed.forall(x => view.namespace.contains(x))

  pure def snapshotOf(v: View): Snapshot = {
    tenant: v.tenant, caps: v.caps,
    effects: v.effects, namespace: v.namespace, status: v.status, delta: v.delta,
  }

  pure def restoreClassBOk(snap: Snapshot, remote: int): bool =
    snap.effects.filter(e => e.cls == "B").forall(e => e.vref == remote)

  pure def restoreClassCOk(snap: Snapshot): bool =
    snap.status == "active"

  pure def restoreClassAOk(snap: Snapshot, view: View): bool =
    snap.tenant == view.tenant and snap.namespace == view.namespace and snap.delta == view.delta

  pure val rootCap: Cap = {
    tenant: "t1",
    path_segments: Set("/ws", "/ws/proj"),
    hosts: Set(),
    ops: Set("read", "write", "exec"),
    ttl: 3600,
  }
  pure val childCapOk: Cap = {
    tenant: "t1",
    path_segments: Set("/ws/proj"),
    hosts: Set(),
    ops: Set("read", "write"),
    ttl: 600,
  }
  pure val childCapAmplified: Cap = {
    tenant: "t1",
    path_segments: Set("/ws", "/etc"),
    hosts: Set("api.example.com"),
    ops: Set("read", "write", "exec", "net"),
    ttl: 3600,
  }
  pure val otherTenantCap: Cap = {
    tenant: "t2",
    path_segments: Set("/ws/proj"),
    hosts: Set(),
    ops: Set("read"),
    ttl: 600,
  }
  pure val netCap: Cap = {
    tenant: "t1",
    path_segments: Set("/ws"),
    hosts: Set("api.example.com"),
    ops: Set("read", "net"),
    ttl: 0,
  }

  pure val effectC: Effect = { id: "e-c1", cls: "C", tenant: "t1", vref: 0 }
  pure val effectB: Effect = { id: "e-b1", cls: "B", tenant: "t1", vref: 1 }

  pure val viewAborted: View = {
    tenant: "t1",
    parent: "",
    caps: Set(rootCap),
    effects: Set(effectC, effectB),
    fired: Set(),
    namespace: Set("blk-a", "blk-b"),
    status: "aborted",
    drain: "",
    delta: Set(),
    depth: 0,
    effectsHash: "",
  }
  pure val viewCommitted: View = {
    tenant: "t1",
    parent: "",
    caps: Set(rootCap),
    effects: Set(effectC, effectB),
    fired: Set("e-b1", "e-c1"),
    namespace: Set("blk-a", "blk-b"),
    status: "committed",
    drain: "BC",
    delta: Set(),
    depth: 0,
    effectsHash: "hc",
  }
  pure val viewChild: View = {
    tenant: "t1",
    parent: "root",
    caps: Set(childCapOk),
    effects: Set(),
    fired: Set(),
    namespace: Set("blk-a"),
    status: "active",
    drain: "",
    delta: Set(),
    depth: 1,
    effectsHash: "",
  }

  var views: str -> View
  var knowledge: str -> Set[str]
  var remoteV: int
  var commitRemoteV: int
  var now: int
  var revokedCaps: Set[Cap]
  var queue: Set[str]
  var running: Set[str]
  var leaseEpoch: str -> int
  var schedEpoch: int
  var queueWait: int
  var lastSeq: int
  var prevSeq: int
  var egressLog: Set[str]
  var drainQueue: Set[Effect]
  var commitViewId: str
  var fireCount: str -> int
  var mintedRefs: Set[str]

  type Attestation = { view: str, seq: int, heartbeat: bool, events: Set[str], sig_valid: bool }

  pure def acceptEvidence(att: Attestation, last: int): bool =
    att.sig_valid and att.heartbeat and att.seq > last

  pure def capValid(c: Cap, at: int): bool =
    c.ttl == 0 or c.ttl > at

  pure def withoutRevoked(caps: Set[Cap], revoked: Set[Cap]): Set[Cap] =
    caps.filter(c => not(revoked.exists(r => capNarrows(c, r))))

  pure def egressOk(caps: Set[Cap], tenant: str, host: str): bool =
    caps.exists(c =>
      c.tenant == tenant and c.ops.contains("net") and c.hosts.contains(host)
        and POLICY_BOUND.exists(p => capNarrows(c, p)))

  pure def reachStep(edges: str -> Set[str], current: Set[str]): Set[str] =
    current.fold(Set(), (acc, x) => acc.union(edges.get(x))).union(current)

  pure def reachableBlocks(edges: str -> Set[str], roots: Set[str]): Set[str] =
    reachStep(edges, reachStep(edges, reachStep(edges, roots)))

  pure def missingBlocks(declared: Set[str], present: Set[str]): Set[str] =
    declared.filter(x => not(present.contains(x)))

  pure def expireView(v: View, at: int): View = {
    tenant: v.tenant, parent: v.parent,
    caps: v.caps.filter(c => capValid(c, at)),
    effects: v.effects, fired: v.fired, namespace: v.namespace, status: v.status, drain: v.drain, delta: v.delta, depth: v.depth, effectsHash: v.effectsHash,
  }

  pure val POLICY_BOUND: Set[Cap] = Set(rootCap, netCap)

  pure def confinedCaps(caps: Set[Cap]): bool =
    caps.forall(c => POLICY_BOUND.exists(p => capNarrows(c, p)))

  pure val ASSUMPTIONS: Set[str] = Set(
    "hardware_correct",
    "boot_establishes_invariants",
    "dma_disabled_or_verified",
    "timing_channels_out_of_scope",
    "compiler_and_linker_correct",
  )

  pure val ATTACKER_VIEW: str = "v2"

  pure def canMint(caps: Set[Cap], minted: Cap): bool =
    caps.exists(p => capNarrows(minted, p))

  pure def effectTenantOk(e: Effect, v: View): bool =
    e.tenant == v.tenant

  pure def withEffects(v: View, effects: Set[Effect]): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: effects, fired: v.fired, namespace: v.namespace, status: v.status, drain: v.drain, delta: v.delta, depth: v.depth, effectsHash: effectsHashOf(effects),
  }
  pure def withFired(v: View, fired: Set[str]): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: v.effects, fired: fired, namespace: v.namespace, status: v.status, drain: v.drain, delta: v.delta, depth: v.depth, effectsHash: v.effectsHash,
  }
  pure def withStatus(v: View, status: str): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: v.effects, fired: v.fired, namespace: v.namespace, status: status, drain: v.drain, delta: v.delta, depth: v.depth, effectsHash: v.effectsHash,
  }
  pure def withNamespace(v: View, namespace: Set[str]): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: v.effects, fired: v.fired, namespace: namespace, status: v.status, drain: v.drain, delta: v.delta, depth: v.depth, effectsHash: v.effectsHash,
  }
  pure def withDelta(v: View, delta: Set[str]): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: v.effects, fired: v.fired, namespace: v.namespace, status: v.status, drain: v.drain, delta: delta, depth: v.depth, effectsHash: v.effectsHash,
  }
  pure def withEffectsHash(v: View, h: str): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: v.effects, fired: v.fired, namespace: v.namespace, status: v.status, drain: v.drain, delta: v.delta, depth: v.depth, effectsHash: h,
  }
  pure def withAborted(v: View): View =
    withDelta(withEffectsHash(withStatus(v, "aborted"), ""), Set())

  pure def withDrain(v: View, drain: str): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: v.effects, fired: v.fired, namespace: v.namespace, status: v.status, drain: drain, delta: v.delta, depth: v.depth, effectsHash: v.effectsHash,
  }

  pure val initialRoot: View = {
    tenant: "t1", parent: "", caps: Set(rootCap),
    effects: Set(), fired: Set(),
    namespace: Set("blk-a", "blk-b"), status: "active", drain: "",
    delta: Set(), depth: 0, effectsHash: "",
  }
  pure val initialChild: View = {
    tenant: "t1", parent: "v0", caps: Set(childCapOk),
    effects: Set(), fired: Set(),
    namespace: Set("blk-a"), status: "active", drain: "",
    delta: Set(), depth: 1, effectsHash: "",
  }
  pure val initialGrandchild: View = {
    tenant: "t1", parent: "v1", caps: Set(childCapOk),
    effects: Set(), fired: Set(),
    namespace: Set("blk-a"), status: "active", drain: "",
    delta: Set(), depth: 2, effectsHash: "",
  }
  pure def freshChild(parentKey: str, parentView: View, at: int, revoked: Set[Cap]): View = {
    tenant: parentView.tenant, parent: parentKey,
    caps: withoutRevoked(parentView.caps.filter(c => capValid(c, at)), revoked),
    effects: Set(), fired: Set(),
    namespace: parentView.namespace, status: "active", drain: "",
    delta: Set(), depth: parentView.depth + 1, effectsHash: "",
  }

  action init = all {
    views' = Map("v0" -> initialRoot, "v1" -> initialChild, "v2" -> initialGrandchild),
    knowledge' = Map("t1" -> Set(), "t2" -> Set()),
    remoteV' = 1,
    commitRemoteV' = 0,
    now' = 0,
    revokedCaps' = Set(),
    queue' = Set(),
    running' = Set(),
    leaseEpoch' = Map("job-a" -> 0, "job-b" -> 0),
    schedEpoch' = 1,
    queueWait' = 0,
    lastSeq' = 0,
    prevSeq' = 0,
    egressLog' = Set(),
    drainQueue' = Set(),
    commitViewId' = "",
    fireCount' = Map("e-b1" -> 0, "e-c1" -> 0),
    mintedRefs' = Set(),
  }

  action submitA(v: str): bool = all {
    views.get(v).status == "active",
    views' = views.set(v, withDelta(views.get(v), views.get(v).delta.union(Set("m1")))),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action submitC(v: str): bool = all {
    views.get(v).status == "active",
    views' = views.set(v, withEffects(views.get(v), views.get(v).effects.union(Set(effectC)))),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action submitB(v: str): bool = all {
    views.get(v).status == "active",
    views' = views.set(v, withEffects(views.get(v), views.get(v).effects.union(Set(effectB)))),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action beginCommit(v: str): bool = all {
    views.get(v).status == "active",
    views.get(v).caps.size() > 0,
    views.get(v).caps.forall(c => capValid(c, now)),
    confinedCaps(views.get(v).caps),
    views.get(v).effects.forall(e => effectTenantOk(e, views.get(v))),
    views.get(v).effects.filter(e => e.cls == "B").forall(e => e.vref == remoteV),
    commitViewId == "",
    views' = views.set(v, withStatus(views.get(v), "committing")),
    drainQueue' = views.get(v).effects,
    commitViewId' = v,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = remoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action fireNext(e: Effect): bool = all {
    commitViewId != "",
    drainQueue.contains(e),
    e.cls == "B" or drainQueue.filter(x => x.cls == "B").size() == 0,
    e.cls == "B" or fireCount.get(e.id) == 0,
    views' = views.set(commitViewId, withFired(views.get(commitViewId), views.get(commitViewId).fired.union(Set(e.id)))),
    drainQueue' = drainQueue.filter(x => x != e),
    fireCount' = if (fireCount.keys().contains(e.id)) fireCount.set(e.id, fireCount.get(e.id) + 1) else fireCount,
    mintedRefs' = mintedRefs,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    commitViewId' = commitViewId,
  }

  action finishCommit(v: str, parent: str): bool = all {
    commitViewId == v,
    drainQueue.size() == 0,
    views.get(v).parent == parent,
    views' = if (parent == "") views.set(v, withEffectsHash(withDrain(withStatus(views.get(v), "committed"), if (cEffects(views.get(v)).size() > 0) "BC" else if (views.get(v).effects.size() > 0) "B" else ""), ""))
      else views.set(parent, withDelta(views.get(parent), views.get(parent).delta.union(views.get(v).delta))).set(v, withEffectsHash(withDrain(withStatus(views.get(v), "committed"), if (cEffects(views.get(v)).size() > 0) "BC" else if (views.get(v).effects.size() > 0) "B" else ""), "")),
    commitViewId' = "",
    drainQueue' = Set(),
    mintedRefs' = mintedRefs.union(Set(v)),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    fireCount' = fireCount,
  }

  action crashRestart: bool = all {
    commitViewId != "",
    drainQueue' = views.get(commitViewId).effects.filter(e => not(views.get(commitViewId).fired.contains(e.id))),
    views' = views,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action abortView(v: str): bool = all {
    views.get(v).status == "active",
    views' = Map(
      "v0" -> if (v == "v0") withAborted(views.get("v0")) else views.get("v0"),
      "v1" -> if ((v == "v0" or v == "v1") and views.get("v1").status == "active") withAborted(views.get("v1")) else views.get("v1"),
      "v2" -> if ((v == "v0" or v == "v1" or v == "v2") and views.get("v2").status == "active") withAborted(views.get("v2")) else views.get("v2"),
    ),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action attackerRead(v: str, h: str): bool = all {
    views.get(v).namespace.contains(h),
    knowledge' = knowledge.set(views.get(v).tenant, knowledge.get(views.get(v).tenant).union(Set(h))),
    views' = views,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action bumpRemote: bool = all {
    remoteV' = remoteV + 1,
    views' = views,
    knowledge' = knowledge,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action reFork: bool = all {
    views.get("v0").status == "active",
    views' = views.set("v1", initialChild),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action tick: bool = all {
    queue.size() == 0 or queueWait < 3,
    now' = now + 1,
    views' = Map(
      "v0" -> expireView(views.get("v0"), now + 1),
      "v1" -> expireView(views.get("v1"), now + 1),
      "v2" -> expireView(views.get("v2"), now + 1),
    ),
    queueWait' = if (queue.size() > 0) queueWait + 1 else 0,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  pure def revokeEverywhere(v: View, target: Cap): View = {
    tenant: v.tenant, parent: v.parent,
    caps: withoutRevoked(v.caps, Set(target)),
    effects: v.effects, fired: v.fired,
    namespace: v.namespace, status: v.status, drain: v.drain, delta: v.delta, depth: v.depth, effectsHash: v.effectsHash,
  }

  action revokeCap(target: Cap): bool = all {
    views' = Map(
      "v0" -> revokeEverywhere(views.get("v0"), target),
      "v1" -> revokeEverywhere(views.get("v1"), target),
      "v2" -> revokeEverywhere(views.get("v2"), target),
    ),
    revokedCaps' = revokedCaps.union(Set(target)),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action enqueue(t: str): bool = all {
    queue' = queue.union(Set(t)),
    views' = views,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action admit(t: str): bool = all {
    queue.contains(t),
    running.size() < 2,
    running' = running.union(Set(t)),
    queue' = queue.filter(x => x != t),
    queueWait' = 0,
    leaseEpoch' = leaseEpoch.set(t, schedEpoch),
    views' = views,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    schedEpoch' = schedEpoch,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action freezeAll: bool = all {
    schedEpoch' = schedEpoch + 1,
    running' = Set(),
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    views' = views,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    leaseEpoch' = leaseEpoch,
  }

  action completeTask(t: str): bool = all {
    running.contains(t),
    leaseEpoch.get(t) == schedEpoch,
    running' = running.filter(x => x != t),
    views' = views,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action enqueueStep = {
    nondet t = Set("job-a", "job-b").oneOf()
    enqueue(t)
  }

  action admitStep = {
    nondet t = Set("job-a", "job-b").oneOf()
    admit(t)
  }

  action completeStep = {
    nondet t = Set("job-a", "job-b").oneOf()
    completeTask(t)
  }

  action revokeStep = {
    nondet target = Set(rootCap, childCapOk).oneOf()
    revokeCap(target)
  }

  action forkView(child: str, parent: str): bool = all {
    views.get(parent).status == "active",
    views.get(parent).depth < 64,
    views' = views.set(child, freshChild(parent, views.get(parent), now, revokedCaps)),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action submitEvidence(att: Attestation): bool = all {
    acceptEvidence(att, lastSeq),
    lastSeq' = att.seq,
    prevSeq' = lastSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    views' = views,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
  }

  action forkStep1 = forkView("v1", "v0")
  action forkStep2 = forkView("v2", "v1")

  action evidenceStep = {
    nondet att = Set(
      { view: "v1", seq: 1, heartbeat: true, events: Set("exec"), sig_valid: true },
      { view: "v1", seq: 1, heartbeat: true, events: Set("exec"), sig_valid: false },
      { view: "v1", seq: 0, heartbeat: false, events: Set(), sig_valid: true },
    ).oneOf()
    submitEvidence(att)
  }

  action attackerMint(v: str, minted: Cap): bool = all {
    v == ATTACKER_VIEW,
    views' = views.set(v, {
      tenant: views.get(v).tenant, parent: views.get(v).parent,
      caps: views.get(v).caps.union(Set(minted)),
      effects: views.get(v).effects, fired: views.get(v).fired,
      namespace: views.get(v).namespace, status: views.get(v).status, drain: views.get(v).drain, delta: views.get(v).delta, depth: views.get(v).depth, effectsHash: views.get(v).effectsHash,
    }),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action attackerRevokeOwn(v: str, target: Cap): bool = all {
    v == ATTACKER_VIEW,
    views.get(v).caps.contains(target),
    views' = views.set(v, revokeEverywhere(views.get(v), target)),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action attackerSubmitForeign(v: str, e: Effect): bool = all {
    v == ATTACKER_VIEW,
    views.get(v).status == "active",
    effectTenantOk(e, views.get(v)),
    views' = views.set(v, withEffects(views.get(v), views.get(v).effects.union(Set(e)))),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
  }

  action attackerEgress(v: str, host: str): bool = all {
    v == ATTACKER_VIEW,
    egressOk(views.get(v).caps, views.get(v).tenant, host),
    egressLog' = egressLog.union(Set(host)),
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    views' = views,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    running' = running,
    leaseEpoch' = leaseEpoch,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
  }

  action attackerMintStep = {
    nondet minted = Set(childCapOk, childCapAmplified, netCap).oneOf()
    attackerMint(ATTACKER_VIEW, minted)
  }

  action attackerRevokeStep = {
    nondet target = Set(rootCap, childCapOk).oneOf()
    attackerRevokeOwn(ATTACKER_VIEW, target)
  }

  action attackerSubmitStep = {
    nondet e = Set(effectB, effectC, { id: "e-x", cls: "C", tenant: "t2", vref: 0 }).oneOf()
    attackerSubmitForeign(ATTACKER_VIEW, e)
  }

  action attackerEgressStep = {
    nondet host = Set("api.example.com", "evil.test").oneOf()
    attackerEgress(ATTACKER_VIEW, host)
  }

  action submitCStep = {
    nondet v = views.keys().oneOf()
    submitC(v)
  }

  action submitBStep = {
    nondet v = views.keys().oneOf()
    submitB(v)
  }

  action commitStep = {
    nondet v = views.keys().oneOf()
    beginCommit(v)
  }

  action abortStep = {
    nondet v = views.keys().oneOf()
    abortView(v)
  }

  action fireStep = {
    nondet e = Set(effectB, effectC).oneOf()
    fireNext(e)
  }

  action submitAStep = {
    nondet v = views.keys().oneOf()
    submitA(v)
  }

  action attackerReadStep = {
    nondet v = views.keys().oneOf()
    nondet h = Set("blk-a", "blk-b", "blk-secret").oneOf()
    attackerRead(v, h)
  }

  action step = any {
    submitCStep,
    submitBStep,
    commitStep,
    abortStep,
    fireStep,
    submitAStep,
    crashRestart,
    attackerReadStep,
    bumpRemote,
    reFork,
    tick,
    revokeStep,
    enqueueStep,
    admitStep,
    freezeAll,
    completeStep,
    forkStep1,
    forkStep2,
    evidenceStep,
    attackerMintStep,
    attackerRevokeStep,
    attackerSubmitStep,
    attackerEgressStep,
  }

  val invI002 = views.keys().forall(k => i002(views.get(k)))
  val invI003 = i003(views)
  val invI001 = knowledge.keys().forall(t =>
    knowledge.get(t).forall(h =>
      views.keys().exists(k =>
        views.get(k).tenant == t and views.get(k).namespace.contains(h))))
  val invConfinement = views.keys().forall(k =>
    k == ATTACKER_VIEW or confinedCaps(views.get(k).caps))
  val invMediation = views.keys().forall(k =>
    views.get(k).fired.forall(id =>
      views.get(k).effects.exists(e => e.id == id)))
  val invTtl = views.keys().forall(k =>
    views.get(k).caps.forall(c => capValid(c, now)))
  val invRevoke = views.keys().forall(k =>
    views.get(k).caps.forall(c => not(revokedCaps.exists(r => capNarrows(c, r)))))
  val invLeaseFence = running.forall(t => leaseEpoch.get(t) == schedEpoch)
  val invAdmission = running.size() <= 2
  val invFairBound = queueWait <= 3
  val invSeqMono = lastSeq >= prevSeq
  val invRevokeScope = views.get("v0").caps.contains(rootCap) or revokedCaps.contains(rootCap)
  val invEgressLog = egressLog.forall(h => h == "api.example.com")
  val invFiredTenant = views.keys().forall(k =>
    views.get(k).fired.forall(id =>
      views.get(k).effects.exists(e => e.id == id and e.tenant == views.get(k).tenant)))
  val invAtMostOnceC = fireCount.get("e-c1") <= 1
  val invDescendantI002 = views.keys().forall(k =>
    views.get(k).parent == "" or
      views.get(views.get(k).parent).status != "aborted" or
      i002(views.get(k)))
  val invMintedRef = views.keys().forall(k =>
    views.get(k).status != "committed" or mintedRefs.contains(k))
  val invAbortClean = views.keys().forall(k =>
    views.get(k).status != "aborted" or
      (views.get(k).effectsHash == "" and views.get(k).delta.size() == 0))

  pure def commitError(v: View, remote: int): str =
    if (v.status != "active") "E-008"
    else if (v.effects.filter(e => e.cls == "B").forall(e => e.vref == remote)) "OK"
    else "E-002"

  pure def submitCError(v: View): str =
    if (v.status == "aborted") "E-003"
    else if (v.status != "active") "E-008"
    else "OK"
  val invDrain = views.keys().forall(k =>
    views.get(k).status != "committed" or
      not(cEffects(views.get(k)).size() > 0) or
      views.get(k).drain == "BC")
  val invClassB = views.keys().forall(k =>
    not(views.get(k).fired.contains("e-b1")) or commitRemoteV == 1)

  val narrowMatrixOk =
    capNarrows(childCapOk, rootCap)
      and not(capNarrows(childCapAmplified, rootCap))
      and not(capNarrows(otherTenantCap, rootCap))
  val abortSilencesCOk = i002(viewAborted) and viewCommitted.fired.contains("e-c1")
  val reachabilityOk = not(i001(viewAborted, Set("blk-secret")))
    and i001(viewAborted, Set("blk-a"))
  val delegationOk = i003(Map("root" -> viewCommitted, "child" -> viewChild))

  run narrowMatrixTest = init.then(submitC("v0")).then(abortView("v0")).expect(narrowMatrixOk)
  run abortSilencesCTest = init.then(submitC("v0")).then(abortView("v0")).expect(abortSilencesCOk and invI002)
  run reachabilityTest = init.then(attackerRead("v0", "blk-a")).expect(reachabilityOk and invI001 and knowledge.get("t1").contains("blk-a") and confinedCaps(views.get("v1").caps) and invConfinement and invMediation)
  run delegationTest = init.then(submitB("v0")).then(beginCommit("v0")).then(fireNext(effectB)).then(finishCommit("v0", "")).expect(delegationOk and invI003)
  run drainOrderTest = init.then(submitB("v0")).then(submitC("v0")).then(beginCommit("v0")).then(fireNext(effectB)).then(fireNext(effectC)).then(finishCommit("v0", "")).expect(views.get("v0").drain == "BC" and invDrain and invAtMostOnceC)
  run crashReplayTest = init.then(submitB("v0")).then(submitC("v0")).then(beginCommit("v0")).then(fireNext(effectB)).then(crashRestart).then(fireNext(effectC)).then(finishCommit("v0", "")).expect(fireCount.get("e-c1") == 1 and invAtMostOnceC)
  run cascadeAbortTest = init.then(submitC("v1")).then(abortView("v0")).expect(views.get("v1").status == "aborted" and invDescendantI002 and not(views.get("v1").fired.contains("e-c1")))
  run errorCodesTest = init.then(submitC("v0")).expect(commitError(views.get("v0"), 1) == "OK" and commitError(views.get("v0"), 2) == "E-002" and submitCError(viewAborted) == "E-003" and commitError(viewAborted, 1) == "E-008")
  run classBPreconditionTest = init.then(submitB("v0")).then(bumpRemote).expect(not(views.get("v0").fired.contains("e-b1")) and invClassB)
  run snapshotRestoreTest = init.then(submitB("v0")).expect(restoreClassBOk(snapshotOf(views.get("v0")), 1) and not(restoreClassBOk(snapshotOf(views.get("v0")), 2)) and restoreClassCOk(snapshotOf(views.get("v0"))))
  run forkResetTest = init.then(abortView("v1")).then(reFork).expect(views.get("v1").status == "active" and views.get("v1").caps == initialChild.caps)
  run egressTest = init.then(submitC("v0")).expect(egressOk(Set(netCap), "t1", "api.example.com") and not(egressOk(Set(rootCap), "t1", "api.example.com")) and not(egressOk(Set(netCap), "t2", "api.example.com")))
  run schedulerTest = init.then(enqueue("job-a")).then(admit("job-a")).then(freezeAll).expect(not(running.contains("job-a")) and invLeaseFence and invAdmission)
  run ttlTest = init.then(tick).expect(capValid(childCapOk, 100) and not(capValid(childCapOk, 700)) and invTtl)
  run revokeTest = init.then(revokeCap(rootCap)).expect(views.get("v1").caps.size() == 0 and views.get("v0").caps.size() == 0 and invRevoke)
  run migrationTest = init.then(submitC("v0")).expect(reachableBlocks(Map("blk-a" -> Set("blk-b"), "blk-b" -> Set()), Set("blk-a")) == Set("blk-a", "blk-b") and missingBlocks(Set("blk-a", "blk-b"), Set("blk-a")) == Set("blk-b"))
  run forkChainTest = init.then(forkStep2).expect(views.get("v2").parent == "v1" and invI003)
  run fairBoundTest = init.then(enqueue("job-a")).then(tick).then(tick).expect(queueWait == 2 and invFairBound)
  run evidenceTest = init.then(submitEvidence({ view: "v1", seq: 1, heartbeat: true, events: Set("exec"), sig_valid: true })).expect(lastSeq == 1 and invSeqMono and not(acceptEvidence({ view: "v1", seq: 1, heartbeat: true, events: Set("exec"), sig_valid: true }, lastSeq)))
  run attackerMintBoundTest = init.then(attackerMint("v2", childCapAmplified)).expect(views.get("v2").caps.contains(childCapAmplified) and not(confinedCaps(views.get("v2").caps)) and not(egressOk(views.get("v2").caps, "t1", "api.example.com")) and invConfinement and invRevokeScope)
  run revokeBlocksCommitTest = init.then(submitC("v0")).then(revokeCap(rootCap)).expect(not(views.get("v0").fired.contains("e-c1")) and invRevoke and invRevokeScope)
  run egressBlockedTest = init.then(attackerSubmitForeign("v2", effectC)).expect(not(egressOk(views.get("v2").caps, "t1", "api.example.com")) and invEgressLog and ASSUMPTIONS.contains("dma_disabled_or_verified") and ASSUMPTIONS.contains("timing_channels_out_of_scope"))
  run snapshotClassATest = init.then(submitC("v0")).expect(restoreClassAOk(snapshotOf(views.get("v0")), views.get("v0")) and invFiredTenant)
}
