from dataclasses import dataclass, field


@dataclass
class TaskSpec:
    task_id: str
    mem_kb: int
    cpu: int
    priority: int = 0
    duration_s: float = 3600.0


@dataclass
class MachineSpec:
    total_mem_kb: int
    total_cpu: int
    reserve_kb: int = 0
    pressure_pct: float = 0.85


@dataclass
class Scheduler:
    machine: MachineSpec
    running: dict = field(default_factory=dict)
    queued: list = field(default_factory=list)
    frozen: dict = field(default_factory=dict)

    def _used_mem(self):
        return sum(t.mem_kb for t in self.running.values())

    def _used_cpu(self):
        return sum(t.cpu for t in self.running.values())

    def _fits(self, task):
        budget = self.machine.total_mem_kb - self.machine.reserve_kb
        return (
            self._used_mem() + task.mem_kb <= budget
            and self._used_cpu() + task.cpu <= self.machine.total_cpu
        )

    def submit(self, task):
        if self._fits(task):
            self.running[task.task_id] = task
            return "running"
        self.queued.append(task)
        self.queued.sort(key=lambda t: (-t.priority, t.task_id))
        return "queued"

    def complete(self, task_id):
        self.running.pop(task_id, None)
        self.frozen.pop(task_id, None)
        admitted = []
        still_queued = []
        for task in self.queued:
            if self._fits(task):
                self.running[task.task_id] = task
                admitted.append(task.task_id)
            else:
                still_queued.append(task)
        self.queued = still_queued
        return admitted

    def pressure_freeze(self, rss_by_task):
        total = sum(rss_by_task.get(tid, t.mem_kb) for tid, t in self.running.items())
        budget = (self.machine.total_mem_kb - self.machine.reserve_kb) * self.machine.pressure_pct
        frozen_now = []
        candidates = sorted(self.running.values(), key=lambda t: (t.priority, t.task_id))
        for task in candidates:
            if total <= budget:
                break
            self.frozen[task.task_id] = self.running.pop(task.task_id)
            total -= rss_by_task.get(task.task_id, task.mem_kb)
            frozen_now.append(task.task_id)
        return frozen_now

    def thaw(self, task_id):
        task = self.frozen.get(task_id)
        if task is None:
            return False
        if not self._fits(task):
            return False
        del self.frozen[task_id]
        self.running[task.task_id] = task
        return True

    def snapshot(self):
        return {
            "running": sorted(self.running.keys()),
            "queued": [t.task_id for t in self.queued],
            "frozen": sorted(self.frozen.keys()),
            "used_mem_kb": self._used_mem(),
            "used_cpu": self._used_cpu(),
        }
