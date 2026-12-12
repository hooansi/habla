#!/usr/bin/env python3
"""Tests for Scripts/vm-lane.py. Run: python3 -m unittest discover Scripts/tests

A stub `tart` stands in for the real tool. The tests check the queue
rules that matter when many agents call at once: the host VM cap,
FIFO grant order, external VMs eating slots, dead tickets, expired
leases, and the boot/release cycle. No real VM starts.
"""

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "vm-lane.py"

STUB = r"""#!/usr/bin/env python3
import json, os, sys, time
state_path = os.environ["STUB_STATE"]

def load():
    try:
        return json.loads(open(state_path).read())
    except Exception:
        return {"vms": {}}

def save(s):
    tmp = state_path + ".tmp." + str(os.getpid())
    open(tmp, "w").write(json.dumps(s))
    os.rename(tmp, state_path)

args = sys.argv[1:]
cmd = args[0]
s = load()
if cmd == "list":
    print(json.dumps([{"Name": n, "Running": v["running"],
                        "State": "running" if v["running"] else "stopped",
                        "Source": "local", "Size": 1, "Disk": 1}
                       for n, v in sorted(s["vms"].items())]))
elif cmd == "clone":
    s["vms"][args[2]] = {"running": False}
    save(s)
elif cmd == "set":
    s["set_args"] = args
    save(s)
elif cmd == "run":
    vm = args[-1]
    s["vms"][vm] = {"running": True}
    save(s)
    while load()["vms"].get(vm, {}).get("running"):
        time.sleep(0.1)
elif cmd == "ip":
    if s["vms"].get(args[1], {}).get("running"):
        print("192.168.64.99")
    else:
        sys.exit(1)
elif cmd == "exec":
    sys.exit(0 if s["vms"].get(args[1], {}).get("running") else 1)
elif cmd == "stop":
    if args[1] in s["vms"]:
        s["vms"][args[1]]["running"] = False
        save(s)
elif cmd == "delete":
    s["vms"].pop(args[1], None)
    save(s)
else:
    sys.exit(2)
"""


class LaneTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.stub = root / "tart-stub"
        self.stub.write_text(STUB)
        self.stub.chmod(0o755)
        self.stub_state = root / "stub-state.json"
        self.state = root / "lanes"
        self.procs = []

    def tearDown(self):
        for p in self.procs:
            if p.poll() is None:
                p.kill()
        self.tmp.cleanup()

    def env(self, max_vms=1, extra_vms=None):
        if extra_vms is not None:
            self.stub_state.write_text(json.dumps({"vms": extra_vms}))
        env = dict(os.environ)
        env.update(HABLA_TART=str(self.stub), HABLA_VM_STATE=str(self.state),
                   HABLA_VM_MAX=str(max_vms), HABLA_VM_POLL="0.1",
                   STUB_STATE=str(self.stub_state))
        return env

    def call(self, args, env, timeout=30):
        return subprocess.run([sys.executable, str(SCRIPT), *args],
                              capture_output=True, text=True,
                              timeout=timeout, env=env)

    def spawn(self, args, env):
        p = subprocess.Popen([sys.executable, str(SCRIPT), *args],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True, env=env)
        self.procs.append(p)
        return p

    def acquire(self, env, owner, *extra):
        res = self.call(["acquire", "--no-boot", "--json",
                         "--owner", owner, *extra], env)
        self.assertEqual(res.returncode, 0, res.stderr)
        return json.loads(res.stdout)

    def release(self, env, lane_id):
        res = self.call(["release", "--lane", lane_id], env)
        self.assertEqual(res.returncode, 0, res.stderr)

    def status(self, env):
        res = self.call(["status", "--json"], env)
        self.assertEqual(res.returncode, 0, res.stderr)
        return json.loads(res.stdout)

    def test_fifo_order_under_cap(self):
        env = self.env(max_vms=1)
        a = self.acquire(env, "agent-a")
        b = self.spawn(["acquire", "--no-boot", "--json",
                        "--owner", "agent-b"], env)
        time.sleep(0.5)
        c = self.spawn(["acquire", "--no-boot", "--json",
                        "--owner", "agent-c"], env)
        time.sleep(0.5)
        self.assertIsNone(b.poll(), "B must wait while A holds the lane")
        self.assertIsNone(c.poll(), "C must wait while A holds the lane")
        queue = [q["owner"] for q in self.status(env)["queue"]]
        self.assertEqual(queue, ["agent-b", "agent-c"])
        self.release(env, a["lane_id"])
        out_b, _ = b.communicate(timeout=15)
        lane_b = json.loads(out_b)
        self.assertIsNone(c.poll(), "C must still wait while B holds the lane")
        self.release(env, lane_b["lane_id"])
        out_c, _ = c.communicate(timeout=15)
        self.release(env, json.loads(out_c)["lane_id"])
        self.assertEqual(self.status(env)["lanes"], [])

    def test_external_vm_eats_a_slot_and_wait_times_out(self):
        env = self.env(max_vms=2,
                       extra_vms={"habla-debug": {"running": True}})
        a = self.acquire(env, "agent-a")
        res = self.call(["acquire", "--no-boot", "--json", "--owner", "agent-b",
                         "--wait-timeout", "2"], env)
        self.assertEqual(res.returncode, 75, res.stderr)
        self.assertEqual(self.status(env)["queue"], [],
                         "a timed-out ticket must leave the queue")
        self.release(env, a["lane_id"])

    def test_dead_ticket_does_not_block_the_queue(self):
        env = self.env(max_vms=1)
        a = self.acquire(env, "agent-a")
        b = self.spawn(["acquire", "--no-boot", "--json",
                        "--owner", "agent-b"], env)
        time.sleep(0.5)
        b.kill()  # agent dies hard; its ticket file stays behind
        b.wait(timeout=10)
        self.release(env, a["lane_id"])
        c = self.acquire(env, "agent-c")
        self.release(env, c["lane_id"])

    def test_expired_lease_is_reaped(self):
        env = self.env(max_vms=1)
        a = self.acquire(env, "agent-a")
        for p in (self.state / "lanes").glob("*.json"):
            rec = json.loads(p.read_text())
            rec["expires"] = time.time() - 1
            p.write_text(json.dumps(rec))
        self.assertEqual(self.status(env)["lanes"], [])
        b = self.acquire(env, "agent-b")
        self.assertNotEqual(b["lane_id"], a["lane_id"])
        self.release(env, b["lane_id"])

    def test_boot_and_release_cycle(self):
        env = self.env(max_vms=2, extra_vms={})
        res = self.call(["acquire", "--json", "--owner", "agent-a",
                         "--boot-timeout", "30"], env)
        self.assertEqual(res.returncode, 0, res.stderr)
        lane = json.loads(res.stdout)
        self.assertEqual(lane["ip"], "192.168.64.99")
        stub = json.loads(self.stub_state.read_text())
        self.assertTrue(stub["vms"][lane["vm_name"]]["running"])
        # Default lane size is 2 CPU / 4096 MB; --cpu/--memory override it.
        self.assertEqual(stub.get("set_args"),
                         ["set", lane["vm_name"], "--random-mac",
                          "--cpu", "2", "--memory", "4096",
                          "--display", "1440x900pt"])
        self.release(env, lane["lane_id"])
        stub = json.loads(self.stub_state.read_text())
        self.assertNotIn(lane["vm_name"], stub["vms"])


if __name__ == "__main__":
    unittest.main()
