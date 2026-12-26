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
  type Effect = { id: str, cls: str, tenant: str }
  type View = {
    tenant: str,
    parent: str,
    caps: Set[Cap],
    effects: Set[Effect],
    fired: Set[str],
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

  pure val effectC: Effect = { id: "e-c1", cls: "C", tenant: "t1" }
  pure val effectB: Effect = { id: "e-b1", cls: "B", tenant: "t1" }

  pure val viewAborted: View = {
    tenant: "t1",
    parent: "",
    caps: Set(rootCap),
    effects: Set(effectC, effectB),
    fired: Set(),
    namespace: Set("blk-a", "blk-b"),
    status: "aborted",
  }
  pure val viewCommitted: View = {
    tenant: "t1",
    parent: "",
    caps: Set(rootCap),
    effects: Set(effectC, effectB),
    fired: Set("e-b1", "e-c1"),
    namespace: Set("blk-a", "blk-b"),
    status: "committed",
  }
  pure val viewChild: View = {
    tenant: "t1",
    parent: "root",
    caps: Set(childCapOk),
    effects: Set(),
    fired: Set(),
    namespace: Set("blk-a"),
    status: "active",
  }

  var dummy: bool

  action init = { dummy' = false }
  action step = { dummy' = true }

  val narrowMatrixOk =
    capNarrows(childCapOk, rootCap)
      and not(capNarrows(childCapAmplified, rootCap))
      and not(capNarrows(otherTenantCap, rootCap))
  val abortSilencesCOk = i002(viewAborted) and viewCommitted.fired.contains("e-c1")
  val reachabilityOk = not(i001(viewAborted, Set("blk-secret")))
    and i001(viewAborted, Set("blk-a"))
  val delegationOk = i003(Map("root" -> viewCommitted, "child" -> viewChild))

  run narrowMatrixTest = init.then(step).expect(narrowMatrixOk)
  run abortSilencesCTest = init.then(step).expect(abortSilencesCOk)
  run reachabilityTest = init.then(step).expect(reachabilityOk)
  run delegationTest = init.then(step).expect(delegationOk)
}
