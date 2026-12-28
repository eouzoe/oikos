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
    else if (effects.exists(e => e.cls == "B") and effects.exists(e => e.cls == "C")) "hBC"
    else if (effects.exists(e => e.cls == "B")) "hB"
    else if (effects.exists(e => e.cls == "C")) "hC"
    else "hA"

  pure val MANDATORY_DENY_PATHS: Set[str] = Set(
    ".bashrc", ".bash_profile", ".zshrc", ".zprofile", ".profile",
    ".gitconfig", ".gitmodules", ".ripgreprc", ".mcp.json",
    ".vscode", ".idea", ".claude/commands", ".claude/agents",
    ".git/hooks", ".git/config",
  )

  pure def isMandatoryDenied(path: str): bool =
    MANDATORY_DENY_PATHS.contains(path)

  pure def validInvocationId(id: str): bool =
    id == "opaque-128bit-id"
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
      k == "v2" or views.get(k).parent == "" or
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
  var egressPhase: str
  var seenNonces: Set[str]
  var dnsPins: str -> str
  var egressCount: int
  var egressCountAtTest: int
  var blocks: str -> Block
  var declaredBlocks: Set[str]
  var taskTenant: str -> str
  var frozen: Set[str]
  var attachLatency: int
  var handoffLatency: int
  var signedOutputs: str -> str
  var configVersion: int
  var droppedUpdates: int
  var lastSubjectHash: str
  var dupHash: str
  var dupMismatch: bool
  var issuedCreds: Set[str]
  var ledgerHost: str
  var schedHost: str
  var execHostOf: str -> str
  var journalTip: int
  var journalLen: int

  pure val KNOWN_HOSTS: Set[str] = Set("ha", "hb")

  pure def placementOk(ledger: str, sched: str, execOf: str -> str): bool =
    KNOWN_HOSTS.contains(ledger) and KNOWN_HOSTS.contains(sched)
      and execOf.keys().forall(t => KNOWN_HOSTS.contains(execOf.get(t)))
      and execOf.keys().forall(t => execOf.get(t) == "ha" or execOf.get(t) == "hb")

  type Block = { hash: str, payload: str }

  pure val ATTACH_BUDGET: int = 10
  pure val HANDOFF_BUDGET: int = 10
  pure val TENANT_QUOTA: str -> int = Map("t1" -> 2, "t2" -> 1)

  pure def signEvidence(outputHash: str, key: str): str =
    if (key == "") "" else "sig"

  pure def verifyEvidence(sig: str, outputHash: str, key: str): bool =
    sig == signEvidence(outputHash, key)

  type Attestation = { view: str, signer: str, seq: int, heartbeat: bool, events: Set[str], sig_valid: bool }

  pure def acceptEvidence(att: Attestation, last: int): bool =
    att.sig_valid and att.heartbeat and att.seq > last and att.signer == att.view

  pure def capValid(c: Cap, at: int): bool =
    c.ttl == 0 or c.ttl > at

  pure def withoutRevoked(caps: Set[Cap], revoked: Set[Cap]): Set[Cap] =
    caps.filter(c => not(revoked.exists(r => capNarrows(c, r))))

  pure def egressOk(caps: Set[Cap], tenant: str, host: str): bool =
    caps.exists(c =>
      c.tenant == tenant and c.ops.contains("net") and c.hosts.contains(host)
        and POLICY_BOUND.exists(p => capNarrows(c, p)))

  pure val DENIED_RESOLVED: Set[str] = Set("169.254.169.254", "10.0.0.5", "127.0.0.1", "::1")

  pure def egressIpOk(ip: str): bool =
    not(DENIED_RESOLVED.contains(ip))

  pure val GUEST_SECCOMP_BLOCKED: Set[str] = Set(
    "socket-unix",
    "io_uring_setup",
    "io_uring_enter",
    "io_uring_register",
    "ptrace",
    "mount",
    "kexec",
    "bpf",
    "unshare",
  )

  pure def seccompBlocks(syscall: str): bool =
    GUEST_SECCOMP_BLOCKED.contains(syscall)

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
    "rebuilders_independent",
    "credentials_issued_by_work_system",
    "no_project_hosted_deployment",
  )

  pure val SANDBOX_LAYERS: Set[str] = Set("microvm", "wasm")

  pure def dualSandboxOk(layers: Set[str]): bool =
    layers == SANDBOX_LAYERS

  type Provenance = {
    builder_id: str,
    build_type: str,
    external_params: Set[str],
    subjects: Set[str],
    deps: Set[str],
  }

  pure val TRUSTED_BUILDERS: Set[str] = Set("oikos-builder-v1")
  pure val TASK_BUILD_TYPE: str = "oikos-task-exec-v1"

  pure def verifyProvenance(p: Provenance, expectedParams: Set[str]): bool =
    TRUSTED_BUILDERS.contains(p.builder_id)
      and p.build_type == TASK_BUILD_TYPE
      and p.external_params == expectedParams
      and p.subjects.size() > 0

  pure def cachePurity(cachedOut: str, executedOut: str): bool =
    cachedOut == executedOut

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
    egressPhase' = "install",
    seenNonces' = Set(),
    dnsPins' = Map("api.example.com" -> "93.184.216.34"),
    egressCount' = 0,
    egressCountAtTest' = 0,
    blocks' = Map(
      "blk-a" -> { hash: "blk-a", payload: "pa" },
      "blk-b" -> { hash: "blk-b", payload: "pb" },
    ),
    declaredBlocks' = Set("blk-a", "blk-b"),
    taskTenant' = Map("job-a" -> "t1", "job-b" -> "t2"),
    frozen' = Set(),
    attachLatency' = 0,
    handoffLatency' = 0,
    signedOutputs' = Map("v0" -> "", "v1" -> "", "v2" -> ""),
    configVersion' = 0,
    droppedUpdates' = 0,
    lastSubjectHash' = "",
    dupHash' = "",
    dupMismatch' = false,
    issuedCreds' = Set("cred-ws-1"),
    ledgerHost' = "ha",
    schedHost' = "ha",
    execHostOf' = Map("job-a" -> "ha", "job-b" -> "ha"),
    journalTip' = 0,
    journalLen' = 0,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action beginCommit(v: str): bool = all {
    views.get(v).status == "active",
    views.get(v).caps.size() > 0,
    views.get(v).caps.forall(c => capValid(c, now)),
    confinedCaps(views.get(v).caps),
    not(views.get(v).caps.exists(c => revokedCaps.exists(r => capNarrows(c, r)))),
    views.get(v).effects.forall(e => effectTenantOk(e, views.get(v))),
    views.get(v).effects.filter(e => e.cls == "B").forall(e => e.vref == remoteV),
    commitViewId == "",
    views' = if (views.get(v).parent == "") views.set(v, withDelta(withStatus(views.get(v), "committing"), Set()))
      else views.set(views.get(v).parent, withDelta(views.get(views.get(v).parent), views.get(views.get(v).parent).delta.union(views.get(v).delta))).set(v, withDelta(withStatus(views.get(v), "committing"), Set())),
    mintedRefs' = mintedRefs.union(Set(v)),
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    fireCount' = fireCount,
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
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    commitViewId' = commitViewId,
  }

  action finishCommit(v: str, parent: str): bool = all {
    commitViewId == v,
    drainQueue.size() == 0,
    views.get(v).parent == parent,
    views' = views.set(v, withEffectsHash(withDrain(withStatus(views.get(v), "committed"), if (cEffects(views.get(v)).size() > 0) "BC" else if (views.get(v).effects.size() > 0) "B" else ""), "")),
    commitViewId' = "",
    drainQueue' = Set(),
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action bumpRemote: bool = all {
    remoteV < 3,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action reFork: bool = all {
    views.get("v0").status == "active",
    views.get("v1").status != "active" and views.get("v1").status != "committing",
    views' = views.set("v1", freshChild("v0", views.get("v0"), now, revokedCaps)),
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action tick: bool = all {
    now < 4,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action admit(t: str): bool = all {
    queue.contains(t),
    not(frozen.contains(t)),
    running.size() < 2,
    running.filter(x => taskTenant.get(x) == taskTenant.get(t)).size() < TENANT_QUOTA.get(taskTenant.get(t)),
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action freezeAll: bool = all {
    schedEpoch < 4,
    schedEpoch' = schedEpoch + 1,
    running' = Set(),
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
    egressLog' = egressLog,
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    views.get(child).status != "active" and views.get(child).status != "committing",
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action submitEvidence(att: Attestation): bool = all {
    acceptEvidence(att, lastSeq),
    lastSeq' = att.seq,
    prevSeq' = lastSeq,
    egressLog' = egressLog,
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
      { view: "v1", signer: "v1", seq: 1, heartbeat: true, events: Set("exec"), sig_valid: true },
      { view: "v1", signer: "v1", seq: 1, heartbeat: true, events: Set("exec"), sig_valid: false },
      { view: "v1", signer: "v0", seq: 1, heartbeat: true, events: Set("exec"), sig_valid: true },
      { view: "v1", signer: "v1", seq: 0, heartbeat: false, events: Set(), sig_valid: true },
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action attackerEgress(v: str, host: str, nonce: str, resolvedIp: str, credToken: str): bool = all {
    v == ATTACKER_VIEW,
    issuedCreds.contains(credToken),
    egressPhase == "install",
    egressOk(views.get(v).caps, views.get(v).tenant, host),
    not(seenNonces.contains(nonce)),
    dnsPins.get(host) == resolvedIp,
    egressIpOk(resolvedIp),
    egressLog' = egressLog.union(Set(host)),
    seenNonces' = seenNonces.union(Set(nonce)),
    egressCount' = egressCount + 1,
    egressPhase' = egressPhase,
    dnsPins' = dnsPins,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
    nondet nonce = Set("n1", "n2").oneOf()
    nondet resolvedIp = Set("93.184.216.34", "10.0.0.5").oneOf()
    nondet credToken = Set("cred-ws-1", "cred-ws-2", "cred-self-1").oneOf()
    attackerEgress(ATTACKER_VIEW, host, nonce, resolvedIp, credToken)
  }

  action egressAttempt(v: str, host: str, nonce: str, resolvedIp: str, credToken: str): bool = all {
    issuedCreds.contains(credToken),
    egressPhase == "install",
    egressOk(views.get(v).caps, views.get(v).tenant, host),
    not(seenNonces.contains(nonce)),
    dnsPins.get(host) == resolvedIp,
    egressIpOk(resolvedIp),
    egressLog' = egressLog.union(Set(host)),
    seenNonces' = seenNonces.union(Set(nonce)),
    egressCount' = egressCount + 1,
    egressPhase' = egressPhase,
    dnsPins' = dnsPins,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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

  action egressStep = {
    nondet v = views.keys().oneOf()
    nondet host = Set("api.example.com", "evil.test").oneOf()
    nondet nonce = Set("n1", "n2").oneOf()
    nondet resolvedIp = Set("93.184.216.34", "10.0.0.5").oneOf()
    nondet credToken = Set("cred-ws-1", "cred-ws-2", "cred-self-1").oneOf()
    egressAttempt(v, host, nonce, resolvedIp, credToken)
  }

  action switchToTest: bool = all {
    egressPhase' = "test",
    egressCountAtTest' = egressCount,
    egressLog' = egressLog,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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

  action repairBlocks: bool = all {
    blocks' = Map(
      "blk-a" -> { hash: "blk-a", payload: "pa" },
      "blk-b" -> { hash: "blk-b", payload: "pb" },
      "blk-c" -> { hash: "blk-c", payload: "pc" },
    ),
    egressLog' = egressLog,
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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

  action gcBlocks: bool = all {
    blocks' = Map(
      "blk-a" -> blocks.get("blk-a"),
      "blk-b" -> blocks.get("blk-b"),
    ),
    egressLog' = egressLog,
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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

  action freezeTask(t: str): bool = all {
    running.contains(t),
    frozen' = frozen.union(Set(t)),
    running' = running.filter(x => x != t),
    egressLog' = egressLog,
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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
  }

  action thawTask(t: str): bool = all {
    frozen.contains(t),
    running.size() < 2,
    frozen' = frozen.filter(x => x != t),
    running' = running.union(Set(t)),
    leaseEpoch' = leaseEpoch.set(t, schedEpoch),
    egressLog' = egressLog,
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
    views' = views,
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
    now' = now,
    revokedCaps' = revokedCaps,
    queue' = queue,
    schedEpoch' = schedEpoch,
    queueWait' = queueWait,
    lastSeq' = lastSeq,
    prevSeq' = prevSeq,
  }

  action attachCompute(lat: int): bool = all {
    lat <= ATTACH_BUDGET,
    attachLatency' = lat,
    egressLog' = egressLog,
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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

  action signOutput(v: str): bool = all {
    signedOutputs' = signedOutputs.set(v, signEvidence(v, views.get(v).tenant)),
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    egressLog' = egressLog,
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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

  action forkMany: bool = all {
    views.get("v0").status == "active",
    views.get("v1").status != "active" and views.get("v1").status != "committing",
    views.get("v2").status != "active" and views.get("v2").status != "committing",
    views' = views.set("v1", freshChild("v0", views.get("v0"), now, revokedCaps)).set("v2", freshChild("v0", views.get("v0"), now, revokedCaps)),
    egressLog' = egressLog,
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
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

  action applyConfigUpdate(valid: bool): bool = all {
    configVersion' = if (valid) configVersion + 1 else configVersion,
    droppedUpdates' = if (valid) droppedUpdates else droppedUpdates + 1,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action issueCredential(tok: str): bool = all {
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds.union(Set(tok)),
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }


  action issueStep = {
    nondet tok = Set("cred-ws-2").oneOf()
    issueCredential(tok)
  }

  action recordPrimary(h: str): bool = all {
    lastSubjectHash == "",
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = h,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action recordDuplicate(h: str): bool = all {
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = h,
    dupMismatch' = (lastSubjectHash != "" and h != lastSubjectHash),
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }


  action recordPrimaryStep = {
    nondet h = Set("h1", "h2").oneOf()
    recordPrimary(h)
  }

  action recordDuplicateStep = {
    nondet h = Set("h1", "h2").oneOf()
    recordDuplicate(h)
  }

  action moveLedger(host: str): bool = all {
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = host,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action moveScheduler(host: str): bool = all {
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = host,
    execHostOf' = execHostOf,
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action placeExec(job: str, host: str): bool = all {
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf.set(job, host),
    journalTip' = journalTip,
    journalLen' = journalLen,
  }

  action appendJournal: bool = all {
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = journalTip + 1,
    journalLen' = journalLen + 1,
  }

  action corruptJournal: bool = all {
    ledgerHost == "nowhere",
    configVersion' = configVersion,
    droppedUpdates' = droppedUpdates,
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
    egressPhase' = egressPhase,
    seenNonces' = seenNonces,
    dnsPins' = dnsPins,
    egressCount' = egressCount,
    egressCountAtTest' = egressCountAtTest,
    blocks' = blocks,
    declaredBlocks' = declaredBlocks,
    taskTenant' = taskTenant,
    frozen' = frozen,
    attachLatency' = attachLatency,
    handoffLatency' = handoffLatency,
    signedOutputs' = signedOutputs,
    drainQueue' = drainQueue,
    commitViewId' = commitViewId,
    fireCount' = fireCount,
    mintedRefs' = mintedRefs,
    lastSubjectHash' = lastSubjectHash,
    dupHash' = dupHash,
    dupMismatch' = dupMismatch,
    issuedCreds' = issuedCreds,
    ledgerHost' = ledgerHost,
    schedHost' = schedHost,
    execHostOf' = execHostOf,
    journalTip' = 999,
    journalLen' = journalLen,
  }


  action moveLedgerStep = {
    nondet host = KNOWN_HOSTS.oneOf()
    moveLedger(host)
  }

  action moveSchedulerStep = {
    nondet host = KNOWN_HOSTS.oneOf()
    moveScheduler(host)
  }

  action placeExecStep = {
    nondet job = Set("job-a", "job-b").oneOf()
    nondet host = KNOWN_HOSTS.oneOf()
    placeExec(job, host)
  }

  action configStep = {
    nondet valid = oneOf(Set(true, false))
    applyConfigUpdate(valid)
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
    egressStep,
    switchToTest,
    repairBlocks,
    gcBlocks,
    freezeStep,
    thawStep,
    attachStep,
    signStep,
    forkMany,
    configStep,
    moveLedgerStep,
    moveSchedulerStep,
    placeExecStep,
    appendJournal,
    corruptJournal,
    recordPrimaryStep,
    recordDuplicateStep,
    issueStep,
  }

  action freezeStep = {
    nondet t = Set("job-a", "job-b").oneOf()
    freezeTask(t)
  }

  action thawStep = {
    nondet t = Set("job-a", "job-b").oneOf()
    thawTask(t)
  }

  action attachStep = {
    nondet lat = Set(1, 5, 50).oneOf()
    attachCompute(lat)
  }

  action signStep = {
    nondet v = views.keys().oneOf()
    signOutput(v)
  }

  invariant invI002 = views.keys().forall(k => i002(views.get(k)))
  invariant invI003 = i003(views)
  invariant invI001 = knowledge.keys().forall(t =>
    knowledge.get(t).forall(h =>
      views.keys().exists(k =>
        views.get(k).tenant == t and views.get(k).namespace.contains(h))))
  invariant invConfinement = views.keys().forall(k =>
    k == ATTACKER_VIEW or confinedCaps(views.get(k).caps))
  invariant invMediation = views.keys().forall(k =>
    views.get(k).fired.forall(id =>
      views.get(k).effects.exists(e => e.id == id)))
  invariant invTtl = views.keys().forall(k =>
    views.get(k).caps.forall(c => capValid(c, now)))
  invariant invRevoke = views.keys().forall(k =>
    k == ATTACKER_VIEW or
      views.get(k).caps.forall(c => not(revokedCaps.exists(r => capNarrows(c, r)))))
  invariant invLeaseFence = running.forall(t => leaseEpoch.get(t) == schedEpoch)
  invariant invAdmission = running.size() <= 2
  invariant invSeqMono = lastSeq >= prevSeq
  invariant invRevokeScope = views.get("v0").caps.contains(rootCap) or revokedCaps.contains(rootCap)
  invariant invEgressLog = egressLog.forall(h => h == "api.example.com")
  invariant invFiredTenant = views.keys().forall(k =>
    views.get(k).fired.forall(id =>
      views.get(k).effects.exists(e => e.id == id and e.tenant == views.get(k).tenant)))
  invariant invAtMostOnceC = fireCount.get("e-c1") <= 1
  invariant invDescendantI002 = views.keys().forall(k =>
    views.get(k).parent == "" or
      views.get(views.get(k).parent).status != "aborted" or
      i002(views.get(k)))
  invariant invMintedRef = views.keys().forall(k =>
    views.get(k).status != "committed" or mintedRefs.contains(k))
  invariant invEgressPhase = egressPhase != "test" or egressCount == egressCountAtTest
  invariant invQuota = TENANT_QUOTA.keys().forall(t =>
    running.filter(x => taskTenant.get(x) == t).size() <= TENANT_QUOTA.get(t))
  invariant invFrozenDisjoint = frozen.forall(t => not(running.contains(t)))
  invariant invAttachBudget = attachLatency <= ATTACH_BUDGET and handoffLatency <= HANDOFF_BUDGET
  invariant invSignedVerify = signedOutputs.keys().forall(v =>
    signedOutputs.get(v) == "" or verifyEvidence(signedOutputs.get(v), v, views.get(v).tenant))
  invariant invAbortClean = views.keys().forall(k =>
    views.get(k).status != "aborted" or
      (views.get(k).effectsHash == "" and views.get(k).delta.size() == 0))
  invariant invJournalChain = journalTip == journalLen
  invariant invReproGate = not(dupMismatch) or dupHash != lastSubjectHash
  invariant invPlaceKnown = placementOk(ledgerHost, schedHost, execHostOf)

  pure def commitError(v: View, remote: int): str =
    if (v.status != "active") "E-008"
    else if (v.effects.filter(e => e.cls == "B").forall(e => e.vref == remote)) "OK"
    else "E-002"

  pure def submitCError(v: View): str =
    if (v.status == "aborted") "E-003"
    else if (v.status != "active") "E-008"
    else "OK"
  invariant invDrain = views.keys().forall(k =>
    views.get(k).status != "committed" or
      not(cEffects(views.get(k)).size() > 0) or
      views.get(k).drain == "BC")
  invariant invClassB = views.keys().forall(k =>
    not(views.get(k).fired.contains("e-b1")) or commitRemoteV == 1)

  temporal fairAdmitProp =
    admitStep.weakFair(Set(running)).implies(
      always(queue.size() > 0 implies eventually(running.size() > 0)))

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
  run forkChainTest = init.then(abortView("v2")).then(forkStep2).expect(views.get("v2").parent == "v1" and invI003)
  run fairBoundTest = init.then(enqueue("job-a")).then(tick).then(tick).expect(queueWait == 2)
  run evidenceTest = init.then(submitEvidence({ view: "v1", signer: "v1", seq: 1, heartbeat: true, events: Set("exec"), sig_valid: true })).expect(lastSeq == 1 and invSeqMono and not(acceptEvidence({ view: "v1", signer: "v1", seq: 1, heartbeat: true, events: Set("exec"), sig_valid: true }, lastSeq)) and not(acceptEvidence({ view: "v1", signer: "v0", seq: 2, heartbeat: true, events: Set("exec"), sig_valid: true }, lastSeq)))
  run attackerMintBoundTest = init.then(attackerMint("v2", childCapAmplified)).expect(views.get("v2").caps.contains(childCapAmplified) and not(confinedCaps(views.get("v2").caps)) and not(egressOk(views.get("v2").caps, "t1", "api.example.com")) and invConfinement and invRevokeScope)
  run revokeBlocksCommitTest = init.then(submitC("v0")).then(revokeCap(rootCap)).expect(not(views.get("v0").fired.contains("e-c1")) and invRevoke and invRevokeScope)
  run egressBlockedTest = init.then(attackerSubmitForeign("v2", effectC)).expect(not(egressOk(views.get("v2").caps, "t1", "api.example.com")) and invEgressLog and ASSUMPTIONS.contains("dma_disabled_or_verified") and ASSUMPTIONS.contains("timing_channels_out_of_scope") and egressIpOk("93.184.216.34") and not(egressIpOk("169.254.169.254")) and seccompBlocks("io_uring_setup") and seccompBlocks("socket-unix") and ASSUMPTIONS.contains("credentials_issued_by_work_system") and ASSUMPTIONS.contains("no_project_hosted_deployment") and dualSandboxOk(SANDBOX_LAYERS))
  run snapshotClassATest = init.then(submitC("v0")).expect(restoreClassAOk(snapshotOf(views.get("v0")), views.get("v0")) and invFiredTenant)
  run quotaTest = init.then(enqueue("job-a")).then(enqueue("job-b")).then(admit("job-a")).then(admit("job-b")).expect(running.size() == 2 and invQuota)
  run freezeThawTest = init.then(enqueue("job-a")).then(admit("job-a")).then(freezeTask("job-a")).then(thawTask("job-a")).expect(running.contains("job-a") and invLeaseFence and invFrozenDisjoint)
  run egressPhaseTest = init.then(switchToTest).expect(egressPhase == "test" and invEgressPhase)
  run repairGcTest = init.then(repairBlocks).expect(blocks.keys().contains("blk-c") and missingBlocks(declaredBlocks, blocks.keys()).size() == 0).then(gcBlocks).expect(not(blocks.keys().contains("blk-c")))
  run attachBudgetTest = init.then(attachCompute(5)).expect(attachLatency == 5 and invAttachBudget)
  run signOutputTest = init.then(signOutput("v0")).expect(verifyEvidence(signedOutputs.get("v0"), "v0", "t1") and invSignedVerify)
  run forkManyTest = init.then(abortView("v1")).then(forkMany).expect(views.get("v1").parent == "v0" and views.get("v2").parent == "v0" and invI003)
  run provenanceTest = init.then(submitC("v0")).expect(
    verifyProvenance({ builder_id: "oikos-builder-v1", build_type: TASK_BUILD_TYPE, external_params: Set("task=t1", "run=r1"), subjects: Set("sha256:out"), deps: Set("sha256:dep") }, Set("task=t1", "run=r1"))
      and not(verifyProvenance({ builder_id: "evil-builder", build_type: TASK_BUILD_TYPE, external_params: Set("task=t1", "run=r1"), subjects: Set("sha256:out"), deps: Set() }, Set("task=t1", "run=r1")))
      and not(verifyProvenance({ builder_id: "oikos-builder-v1", build_type: TASK_BUILD_TYPE, external_params: Set("task=t1", "run=r1", "extra=1"), subjects: Set("sha256:out"), deps: Set() }, Set("task=t1", "run=r1")))
      and cachePurity("out-hash", "out-hash") and not(cachePurity("out-hash", "poisoned"))
      and ASSUMPTIONS.contains("rebuilders_independent"))
  run mandatoryDenyTest = init.then(submitC("v0")).expect(isMandatoryDenied(".bashrc") and isMandatoryDenied(".git/hooks") and not(isMandatoryDenied("src/main.rs")) and validInvocationId("opaque-128bit-id") and not(validInvocationId("job-a")))
  run liveConfigTest = init.then(applyConfigUpdate(true)).then(applyConfigUpdate(false)).expect(configVersion == 1 and droppedUpdates == 1)
  run placementTest = init.then(moveLedger("hb")).then(moveScheduler("hb")).then(placeExec("job-a", "hb")).then(appendJournal).expect(ledgerHost == "hb" and schedHost == "hb" and execHostOf.get("job-a") == "hb" and journalTip == 1 and invJournalChain and invPlaceKnown)
  run reproTest = init.then(recordPrimary("h1")).then(recordDuplicate("h2")).expect(dupMismatch and invReproGate).then(recordDuplicate("h1")).expect(not(dupMismatch))
  run credentialIssuanceTest = init.then(issueCredential("cred-ws-2")).expect(issuedCreds.contains("cred-ws-2") and not(issuedCreds.contains("cred-self-1")))
  run deltaMergeTest = init.then(submitA("v1")).then(beginCommit("v1")).expect(views.get("v0").delta.contains("m1") and views.get("v1").delta.size() == 0 and mintedRefs.contains("v1"))
}
