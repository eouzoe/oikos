module oikos_definition {

  pure val MODULES: Set[{ name: str, layer: str, invariants: Set[str] }] = Set(
    { name: "apeiron-core", layer: "substrate", invariants: Set("I-001") },
    { name: "workspace-store", layer: "state", invariants: Set("I-001") },
    { name: "compute-fleet", layer: "compute", invariants: Set("I-002") },
    { name: "egress-plane", layer: "compute", invariants: Set("I-002", "I-003") },
    { name: "migration", layer: "state", invariants: Set("I-001") },
    { name: "effect-executor", layer: "kernel-edge", invariants: Set("I-002", "I-003") },
  )

  type Cap = { tenant: str, path_segments: Set[str], ops: Set[str], ttl: int }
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
  }
  type Snapshot = {
    tenant: str,
    caps: Set[Cap],
    effects: Set[Effect],
    namespace: Set[str],
    status: str,
  }

  pure def capNarrows(child: Cap, parent: Cap): bool =
    child.tenant == parent.tenant
      and child.ops.forall(o => parent.ops.contains(o))
      and parent.path_segments.forall(s => child.path_segments.contains(s))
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
    effects: v.effects, namespace: v.namespace, status: v.status,
  }

  pure def restoreClassBOk(snap: Snapshot, remote: int): bool =
    snap.effects.filter(e => e.cls == "B").forall(e => e.vref == remote)

  pure def restoreClassCOk(snap: Snapshot): bool =
    snap.status == "active"

  pure val rootCap: Cap = {
    tenant: "t1",
    path_segments: Set("/ws"),
    ops: Set("read", "write", "exec"),
    ttl: 3600,
  }
  pure val childCapOk: Cap = {
    tenant: "t1",
    path_segments: Set("/ws", "/ws/proj"),
    ops: Set("read", "write"),
    ttl: 600,
  }
  pure val childCapAmplified: Cap = {
    tenant: "t1",
    path_segments: Set("/ws"),
    ops: Set("read", "write", "exec", "net"),
    ttl: 3600,
  }
  pure val otherTenantCap: Cap = {
    tenant: "t2",
    path_segments: Set("/ws", "/ws/proj"),
    ops: Set("read"),
    ttl: 600,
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
  }

  var views: str -> View
  var knowledge: str -> Set[str]
  var remoteV: int
  var commitRemoteV: int

  pure val POLICY_BOUND: Set[Cap] = Set(rootCap)

  pure def confinedCaps(caps: Set[Cap]): bool =
    caps.forall(c => POLICY_BOUND.exists(p => capNarrows(c, p)))

  pure def withEffects(v: View, effects: Set[Effect]): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: effects, fired: v.fired, namespace: v.namespace, status: v.status, drain: v.drain,
  }
  pure def withFired(v: View, fired: Set[str]): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: v.effects, fired: fired, namespace: v.namespace, status: v.status, drain: v.drain,
  }
  pure def withStatus(v: View, status: str): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: v.effects, fired: v.fired, namespace: v.namespace, status: status, drain: v.drain,
  }
  pure def withDrain(v: View, drain: str): View = {
    tenant: v.tenant, parent: v.parent, caps: v.caps,
    effects: v.effects, fired: v.fired, namespace: v.namespace, status: v.status, drain: drain,
  }

  pure val initialRoot: View = {
    tenant: "t1", parent: "", caps: Set(rootCap),
    effects: Set(), fired: Set(),
    namespace: Set("blk-a", "blk-b"), status: "active", drain: "",
  }
  pure val initialChild: View = {
    tenant: "t1", parent: "v0", caps: Set(childCapOk),
    effects: Set(), fired: Set(),
    namespace: Set("blk-a"), status: "active", drain: "",
  }

  action init = all {
    views' = Map("v0" -> initialRoot, "v1" -> initialChild),
    knowledge' = Map("t1" -> Set(), "t2" -> Set()),
    remoteV' = 1,
    commitRemoteV' = 0,
  }

  action submitC(v: str): bool = all {
    views.get(v).status == "active",
    views' = views.set(v, withEffects(views.get(v), views.get(v).effects.union(Set(effectC)))),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
  }

  action submitB(v: str): bool = all {
    views.get(v).status == "active",
    views' = views.set(v, withEffects(views.get(v), views.get(v).effects.union(Set(effectB)))),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
  }

  action commitView(v: str): bool = all {
    views.get(v).status == "active",
    views.get(v).effects.filter(e => e.cls == "B").forall(e => e.vref == remoteV),
    views' = views.set(v, withDrain(withFired(withStatus(views.get(v), "committed"), views.get(v).effects.map(e => e.id)), if (cEffects(views.get(v)).size() > 0) "BC" else if (views.get(v).effects.size() > 0) "B" else "")),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = remoteV,
  }

  action abortView(v: str): bool = all {
    views.get(v).status == "active",
    views' = views.set(v, withStatus(views.get(v), "aborted")),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
  }

  action attackerFire(v: str, e: Effect): bool = all {
    views.get(v).status == "committed",
    views.get(v).effects.contains(e),
    views' = views.set(v, withFired(views.get(v), views.get(v).fired.union(Set(e.id)))),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
  }

  action attackerRead(v: str, h: str): bool = all {
    views.get(v).namespace.contains(h),
    knowledge' = knowledge.set(views.get(v).tenant, knowledge.get(views.get(v).tenant).union(Set(h))),
    views' = views,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
  }

  action bumpRemote: bool = all {
    remoteV' = remoteV + 1,
    views' = views,
    knowledge' = knowledge,
    commitRemoteV' = commitRemoteV,
  }

  action reFork: bool = all {
    views.get("v0").status == "active",
    views' = views.set("v1", initialChild),
    knowledge' = knowledge,
    remoteV' = remoteV,
    commitRemoteV' = commitRemoteV,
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
    commitView(v)
  }

  action abortStep = {
    nondet v = views.keys().oneOf()
    abortView(v)
  }

  action attackerFireStep = {
    nondet v = views.keys().oneOf()
    nondet e = Set(effectB, effectC).oneOf()
    attackerFire(v, e)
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
    attackerFireStep,
    attackerReadStep,
    bumpRemote,
    reFork,
  }

  val invI002 = views.keys().forall(k => i002(views.get(k)))
  val invI003 = i003(views)
  val invI001 = knowledge.keys().forall(t =>
    knowledge.get(t).forall(h =>
      views.keys().exists(k =>
        views.get(k).tenant == t and views.get(k).namespace.contains(h))))
  val invConfinement = views.keys().forall(k => confinedCaps(views.get(k).caps))
  val invMediation = views.keys().forall(k =>
    views.get(k).fired.forall(id =>
      views.get(k).effects.exists(e => e.id == id)))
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
  run delegationTest = init.then(submitB("v0")).then(commitView("v0")).expect(delegationOk and invI003)
  run drainOrderTest = init.then(submitB("v0")).then(submitC("v0")).then(commitView("v0")).expect(views.get("v0").drain == "BC" and invDrain)
  run classBPreconditionTest = init.then(submitB("v0")).then(bumpRemote).expect(not(views.get("v0").fired.contains("e-b1")) and invClassB)
  run snapshotRestoreTest = init.then(submitB("v0")).expect(restoreClassBOk(snapshotOf(views.get("v0")), 1) and not(restoreClassBOk(snapshotOf(views.get("v0")), 2)) and restoreClassCOk(snapshotOf(views.get("v0"))))
  run forkResetTest = init.then(abortView("v1")).then(reFork).expect(views.get("v1").status == "active" and views.get("v1").caps == initialChild.caps)
}
