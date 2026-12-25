import unittest

from scheduler import MachineSpec, Scheduler, TaskSpec


def machine(mem_kb=2097152, cpu=6, reserve_kb=524288):
    return MachineSpec(total_mem_kb=mem_kb, total_cpu=cpu, reserve_kb=reserve_kb)


class AdmissionTests(unittest.TestCase):
    def test_admits_within_budget(self):
        s = Scheduler(machine())
        t = TaskSpec("a", mem_kb=380000, cpu=2)
        self.assertEqual(s.submit(t), "running")

    def test_queues_when_cpu_saturated(self):
        s = Scheduler(machine(cpu=4))
        self.assertEqual(s.submit(TaskSpec("a", 100000, 2)), "running")
        self.assertEqual(s.submit(TaskSpec("b", 100000, 2)), "running")
        self.assertEqual(s.submit(TaskSpec("c", 100000, 2)), "queued")

    def test_queues_when_memory_saturated(self):
        s = Scheduler(machine(mem_kb=1048576, reserve_kb=0, cpu=64))
        self.assertEqual(s.submit(TaskSpec("a", 600000, 1)), "running")
        self.assertEqual(s.submit(TaskSpec("b", 600000, 1)), "queued")

    def test_complete_admits_queued_in_priority_order(self):
        s = Scheduler(machine(cpu=2))
        s.submit(TaskSpec("run", 100000, 2))
        s.submit(TaskSpec("low", 100000, 2, priority=1))
        s.submit(TaskSpec("high", 100000, 2, priority=9))
        admitted = s.complete("run")
        self.assertEqual(admitted, ["high"])
        self.assertEqual(s.snapshot()["queued"], ["low"])

    def test_oversized_task_never_admitted(self):
        s = Scheduler(machine(mem_kb=1048576, reserve_kb=0))
        result = s.submit(TaskSpec("huge", mem_kb=2097152, cpu=1))
        self.assertEqual(result, "queued")
        self.assertEqual(s.complete("nonexistent"), [])


class PressureTests(unittest.TestCase):
    def test_freezes_lowest_priority_first(self):
        s = Scheduler(machine(mem_kb=1048576, reserve_kb=0, cpu=64))
        s.submit(TaskSpec("a", 300000, 1, priority=5))
        s.submit(TaskSpec("b", 300000, 1, priority=1))
        s.submit(TaskSpec("c", 300000, 1, priority=9))
        rss = {"a": 300000, "b": 300000, "c": 300000}
        frozen = s.pressure_freeze(rss)
        self.assertEqual(frozen, ["b"])
        self.assertEqual(sorted(s.frozen.keys()), ["b"])

    def test_no_freeze_under_pressure_threshold(self):
        s = Scheduler(machine())
        s.submit(TaskSpec("a", 100000, 1))
        rss = {"a": 100000}
        self.assertEqual(s.pressure_freeze(rss), [])

    def test_thaw_only_when_fits(self):
        s = Scheduler(machine(mem_kb=1048576, reserve_kb=0, cpu=4))
        s.submit(TaskSpec("a", 600000, 2, priority=1))
        s.submit(TaskSpec("b", 400000, 2, priority=9))
        frozen = s.pressure_freeze({"a": 600000, "b": 400000})
        self.assertEqual(frozen, ["a"])
        s.submit(TaskSpec("c", 600000, 2, priority=5))
        self.assertFalse(s.thaw("a"))
        s.complete("c")
        self.assertTrue(s.thaw("a"))


class DeterminismTests(unittest.TestCase):
    def test_same_trace_same_decisions(self):
        def run():
            s = Scheduler(machine())
            log = []
            log.append(s.submit(TaskSpec("a", 380000, 2, priority=1)))
            log.append(s.submit(TaskSpec("b", 380000, 2, priority=2)))
            log.append(s.submit(TaskSpec("c", 380000, 2, priority=3)))
            log.append(s.submit(TaskSpec("d", 380000, 2, priority=4)))
            log.append(tuple(s.complete("a")))
            return log, s.snapshot()

        self.assertEqual(run(), run())


if __name__ == "__main__":
    unittest.main()
