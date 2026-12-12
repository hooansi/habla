#!/usr/bin/env python3
"""Allocate ephemeral Tart VM lanes to agents on this host.

Apple's Virtualization framework runs at most two macOS VMs at a time.
This tool turns that hard limit into a fair queue: `acquire` blocks
until a lane is free, then clones and boots a private VM for the
caller. `release` stops and deletes the VM and frees the lane.

State lives in ~/.local/state/habla-vm-lanes (override: HABLA_VM_STATE).
A single flock guards all queue and lane records, so any number of
agents may call this tool at the same time. Tickets grant lanes in
arrival order (FIFO). Dead tickets and expired leases are reaped by
the next caller, so a crashed agent cannot hold a lane forever.
"""

import argparse
import fcntl
import json
import os
import signal
import subprocess
import sys
import time
import uuid
from contextlib import contextmanager
from pathlib import Path

TART = os.environ.get("HABLA_TART", "/opt/homebrew/bin/tart")
STATE = Path(os.environ.get(
    "HABLA_VM_STATE", Path.home() / ".local" / "state" / "habla-vm-lanes"))
MAX_VMS = int(os.environ.get("HABLA_VM_MAX", "2"))
BASE_VM = os.environ.get("HABLA_VM_BASE", "habla-base")
VM_PREFIX = os.environ.get("HABLA_VM_PREFIX", "habla-lane")
POLL_SECONDS = float(os.environ.get("HABLA_VM_POLL", "1"))
DEFAULT_TTL_MINUTES = 120
EX_TEMPFAIL = 75


def log(msg):
    print(f"vm-lane: {msg}", file=sys.stderr, flush=True)


def now():
    return time.time()


def pid_alive(pid):
    if not pid:
        return False
    try:
        os.kill(pid, 0)
        return True
    except (ProcessLookupError, PermissionError):
        return False
    except OSError:
        return False


@contextmanager
def locked():
    STATE.mkdir(parents=True, exist_ok=True)
    (STATE / "queue").mkdir(exist_ok=True)
    (STATE / "lanes").mkdir(exist_ok=True)
    (STATE / "logs").mkdir(exist_ok=True)
    with open(STATE / "lock", "a+") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh, fcntl.LOCK_UN)


def write_json(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2) + "\n")
    tmp.rename(path)


def read_json(path):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return None


def tickets():
    out = []
    for p in sorted((STATE / "queue").glob("*.json")):
        rec = read_json(p)
        if rec:
            rec["_path"] = str(p)
            out.append(rec)
    return sorted(out, key=lambda r: r["seq"])


def lanes():
    out = []
    for p in sorted((STATE / "lanes").glob("*.json")):
        rec = read_json(p)
        if rec:
            rec["_path"] = str(p)
            out.append(rec)
    return out


def next_seq():
    counter = STATE / "counter"
    try:
        seq = int(counter.read_text().strip())
    except (OSError, ValueError):
        seq = 0
    seq += 1
    counter.write_text(str(seq))
    return seq


def tart(*args, timeout=60, check=True):
    return subprocess.run([TART, *args], capture_output=True, text=True,
                          timeout=timeout, check=check)


def running_vms():
    """Names of VMs Tart reports as running. Empty on any error."""
    try:
        res = tart("list", "--format", "json", timeout=15)
        return {v["Name"] for v in json.loads(res.stdout) if v.get("Running")}
    except Exception as exc:  # keep queue moving if Tart hiccups
        log(f"cannot list VMs ({exc}); assume none run")
        return set()


def destroy_vm(vm_name):
    """Stop and delete a VM. Never raise."""
    if not vm_name:
        return
    for args, timeout in ((("stop", vm_name, "-t", "10"), 30),
                          (("delete", vm_name), 30)):
        try:
            tart(*args, timeout=timeout, check=False)
        except Exception as exc:
            log(f"tart {args[0]} {vm_name} failed: {exc}")


def gc_locked():
    """Reap dead tickets and expired lanes. Call under locked()."""
    for rec in tickets():
        if not pid_alive(rec.get("pid")):
            Path(rec["_path"]).unlink(missing_ok=True)
            log(f"reaped dead ticket {rec['ticket']} (owner {rec.get('owner')})")
    for rec in lanes():
        if rec.get("expires", 0) < now():
            Path(rec["_path"]).unlink(missing_ok=True)
            log(f"lease expired for lane {rec['lane_id']} "
                f"(owner {rec.get('owner')}); delete VM {rec.get('vm_name')}")
            destroy_vm(rec.get("vm_name"))


def capacity_used():
    """VM slots in use: live lane leases plus external running VMs."""
    lane_records = lanes()
    lane_vms = {r.get("vm_name") for r in lane_records}
    external = running_vms() - lane_vms
    return len(lane_records) + len(external), external


def try_claim(ticket):
    """Grant a lane to the oldest live ticket. Call under locked()."""
    live = tickets()
    if not live or live[0]["ticket"] != ticket:
        return None, live
    used, _external = capacity_used()
    if used >= MAX_VMS:
        return None, live
    taken = {r["slot"] for r in lanes()}
    slot = 1
    while slot in taken:
        slot += 1
    rec = live[0]
    lane = {
        "lane_id": ticket,
        "slot": slot,
        "vm_name": f"{VM_PREFIX}-{slot}",
        "owner": rec.get("owner"),
        "created": now(),
        "heartbeat": now(),
        "expires": now() + rec.get("ttl_seconds", DEFAULT_TTL_MINUTES * 60),
        "runner_pid": None,
        "ip": None,
    }
    write_json(STATE / "lanes" / f"{slot}.json", lane)
    Path(rec["_path"]).unlink(missing_ok=True)
    return lane, live


def boot_vm(lane, opts):
    """Clone the base VM and boot the lane VM headless. Return its IP."""
    vm = lane["vm_name"]
    destroy_vm(vm)  # clear a half-dead VM with this name
    tart("clone", BASE_VM, vm, timeout=300)
    # Random MAC only: a new serial makes macOS treat the clone as a
    # migrated machine and relaunch the Setup Assistant over the desktop.
    tart("set", vm, "--random-mac",
         "--cpu", str(opts.cpu), "--memory", str(opts.memory),
         "--display", opts.display, timeout=60)
    cmd = [TART, "run", "--no-graphics"]
    if opts.workdir:
        cmd.append(f"--dir=habla:{opts.workdir}")
    for extra in opts.dir or []:
        cmd.append(f"--dir={extra}")
    cmd.append(vm)
    log_file = open(STATE / "logs" / f"{vm}.log", "ab")
    runner = subprocess.Popen(cmd, stdin=subprocess.DEVNULL,
                              stdout=log_file, stderr=log_file,
                              start_new_session=True)
    lane["runner_pid"] = runner.pid
    deadline = now() + opts.boot_timeout
    ip = None
    while now() < deadline:
        if runner.poll() is not None:
            raise RuntimeError(f"tart run exited early for {vm}; "
                               f"see {STATE}/logs/{vm}.log")
        try:
            res = tart("ip", vm, timeout=10, check=False)
            if res.returncode == 0 and res.stdout.strip():
                ip = res.stdout.strip()
                break
        except Exception:
            pass
        time.sleep(2)
    if not ip:
        raise RuntimeError(f"VM {vm} gave no IP in {opts.boot_timeout}s")
    lane["ip"] = ip
    while now() < deadline:  # guest agent answers only when the OS is up
        try:
            if tart("exec", vm, "true", timeout=15, check=False).returncode == 0:
                return ip
        except Exception:
            pass
        time.sleep(3)
    raise RuntimeError(f"guest agent in {vm} did not answer in time")


def save_lane(lane):
    with locked():
        write_json(STATE / "lanes" / f"{lane['slot']}.json",
                   {k: v for k, v in lane.items() if k != "_path"})


def drop_lane(lane_id):
    """Remove a lane record and return it, or None."""
    with locked():
        for rec in lanes():
            if rec["lane_id"] == lane_id:
                Path(rec["_path"]).unlink(missing_ok=True)
                return rec
    return None


def emit(lane, as_json):
    vm = lane["vm_name"]
    ip = lane.get("ip") or ""
    data = {"lane_id": lane["lane_id"], "slot": lane["slot"],
            "vm_name": vm, "ip": ip, "owner": lane.get("owner"),
            "expires": lane.get("expires")}
    if as_json:
        print(json.dumps(data))
    else:
        print(f'HABLA_VM_LANE="{lane["lane_id"]}"')
        print(f'HABLA_VM_NAME="{vm}"')
        print(f'HABLA_VM_IP="{ip}"')
        print(f'HABLA_VM_SSH="sshpass -p admin ssh -o '
              f'PreferredAuthentications=password -o PubkeyAuthentication=no '
              f'-o IdentitiesOnly=yes -o StrictHostKeyChecking=no '
              f'admin@{ip}"')


def cmd_acquire(opts):
    owner = opts.owner or os.environ.get("HABLA_VM_OWNER") or f"pid-{os.getpid()}"
    ticket = uuid.uuid4().hex[:12]
    with locked():
        gc_locked()
        seq = next_seq()
        write_json(STATE / "queue" / f"{seq:08d}-{ticket}.json", {
            "ticket": ticket, "seq": seq, "pid": os.getpid(),
            "owner": owner, "created": now(),
            "ttl_seconds": int(opts.ttl * 60)})

    def drop_ticket(_sig=None, _frame=None):
        try:
            with locked():
                for rec in tickets():
                    if rec["ticket"] == ticket:
                        Path(rec["_path"]).unlink(missing_ok=True)
        except Exception:
            pass
        if _sig is not None:
            sys.exit(130)

    signal.signal(signal.SIGINT, drop_ticket)
    signal.signal(signal.SIGTERM, drop_ticket)
    log(f"ticket {ticket} queued for {owner}; wait for a lane "
        f"(capacity {MAX_VMS} VMs on this host)")
    wait_deadline = now() + opts.wait_timeout if opts.wait_timeout else None
    last_report = 0.0
    lane = None
    while lane is None:
        with locked():
            gc_locked()
            lane, live = try_claim(ticket)
            position = next((i + 1 for i, r in enumerate(live)
                             if r["ticket"] == ticket), 0)
            used, external = capacity_used()
        if lane is not None:
            break
        if wait_deadline and now() > wait_deadline:
            drop_ticket()
            log(f"no lane after {opts.wait_timeout}s; give up")
            return EX_TEMPFAIL
        if now() - last_report >= 15:
            ext = f"; external VMs: {sorted(external)}" if external else ""
            log(f"queue position {position}; {used}/{MAX_VMS} VM slots in use{ext}")
            last_report = now()
        time.sleep(POLL_SECONDS)
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    signal.signal(signal.SIGTERM, signal.SIG_DFL)
    log(f"lane {lane['slot']} granted: VM {lane['vm_name']}")
    if not opts.no_boot:
        try:
            boot_vm(lane, opts)
            save_lane(lane)
        except Exception as exc:
            log(f"boot failed: {exc}; release lane {lane['slot']}")
            drop_lane(lane["lane_id"])
            destroy_vm(lane["vm_name"])
            return 1
    emit(lane, opts.json)
    return 0


def cmd_release(opts):
    rec = drop_lane(opts.lane) if opts.lane else None
    if rec is None and opts.vm:
        with locked():
            for r in lanes():
                if r.get("vm_name") == opts.vm:
                    Path(r["_path"]).unlink(missing_ok=True)
                    rec = r
    if rec is None:
        log(f"no such lane: {opts.lane or opts.vm}")
        return 1
    destroy_vm(rec.get("vm_name"))
    log(f"lane {rec['slot']} released; VM {rec.get('vm_name')} deleted")
    return 0


def cmd_heartbeat(opts):
    with locked():
        for rec in lanes():
            if rec["lane_id"] == opts.lane:
                rec["heartbeat"] = now()
                rec["expires"] = now() + opts.extend * 60
                write_json(Path(rec["_path"]),
                           {k: v for k, v in rec.items() if k != "_path"})
                log(f"lane {rec['slot']} lease extended by {opts.extend} min")
                return 0
    log(f"no such lane: {opts.lane}")
    return 1


def fmt_age(seconds):
    seconds = int(max(seconds, 0))
    return f"{seconds // 3600}h{(seconds % 3600) // 60:02d}m{seconds % 60:02d}s"


def cmd_status(opts):
    with locked():
        gc_locked()
        lane_records, queue = lanes(), tickets()
        used, external = capacity_used()
    data = {"max_vms": MAX_VMS, "used": used,
            "external_running": sorted(external),
            "lanes": [{k: v for k, v in r.items() if k != "_path"}
                      for r in lane_records],
            "queue": [{k: v for k, v in r.items() if k != "_path"}
                      for r in queue]}
    if opts.json:
        print(json.dumps(data, indent=2))
        return 0
    print(f"VM slots: {used}/{MAX_VMS} in use")
    if external:
        print(f"External VMs (not lanes): {', '.join(sorted(external))}")
    for r in lane_records:
        left = r.get("expires", 0) - now()
        print(f"lane {r['slot']}: {r.get('vm_name')} owner={r.get('owner')} "
              f"ip={r.get('ip') or '-'} lease left {fmt_age(left)} "
              f"lane_id={r['lane_id']}")
    for i, r in enumerate(queue, 1):
        print(f"queue {i}: owner={r.get('owner')} "
              f"waiting {fmt_age(now() - r.get('created', now()))} "
              f"ticket={r['ticket']}")
    if not lane_records and not queue:
        print("No lanes held. No agents waiting.")
    return 0


def cmd_gc(_opts):
    with locked():
        gc_locked()
    log("gc done")
    return 0


def cmd_run(opts):
    # Call acquire as a child so this process keeps a clean stdout contract.
    this = [sys.executable, str(Path(__file__).resolve())]
    res = subprocess.run(this + ["acquire", "--json",
                                 "--ttl", str(opts.ttl),
                                 "--cpu", str(opts.cpu),
                                 "--memory", str(opts.memory),
                                 "--display", opts.display,
                                 "--boot-timeout", str(opts.boot_timeout)]
                         + (["--owner", opts.owner] if opts.owner else [])
                         + (["--workdir", opts.workdir] if opts.workdir else [])
                         + (["--wait-timeout", str(opts.wait_timeout)]
                            if opts.wait_timeout else [])
                         + [f"--dir={d}" for d in (opts.dir or [])],
                         capture_output=True, text=True)
    sys.stderr.write(res.stderr)
    if res.returncode != 0:
        return res.returncode
    lane = json.loads(res.stdout)
    env = dict(os.environ)
    env["HABLA_VM_LANE"] = lane["lane_id"]
    env["HABLA_VM_NAME"] = lane["vm_name"]
    env["HABLA_VM_IP"] = lane.get("ip") or ""
    try:
        return subprocess.run(opts.command, env=env).returncode
    finally:
        subprocess.run(this + ["release", "--lane", lane["lane_id"]],
                       capture_output=True)


def add_boot_args(parser):
    # Default lane size: 2 CPU / 4096 MB cold-builds Habla in-guest
    # with no guest swap, and leaves host RAM for the agent processes.
    parser.add_argument("--cpu", type=int, default=2,
                        help="guest CPUs (default: 2)")
    parser.add_argument("--memory", type=int, default=4096,
                        help="guest memory in MB (default: 4096)")
    parser.add_argument("--display", default="1440x900pt")
    parser.add_argument("--workdir", default=None,
                        help="host repo dir to mount as shared folder 'habla'")
    parser.add_argument("--dir", action="append", default=None,
                        help="extra Tart --dir share, repeatable")
    parser.add_argument("--boot-timeout", type=int, default=300,
                        help="seconds to wait for IP and guest agent")


def add_wait_args(parser):
    parser.add_argument("--owner", default=None,
                        help="label for status output (default: $HABLA_VM_OWNER)")
    parser.add_argument("--ttl", type=int, default=DEFAULT_TTL_MINUTES,
                        help="lease length in minutes (default: 120)")
    parser.add_argument("--wait-timeout", type=int, default=0,
                        help="give up queuing after N seconds (0: wait forever)")


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Queue agents for ephemeral Tart VM lanes. "
                    "acquire blocks until a lane VM is booted.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("acquire", help="wait for a lane, boot its VM, print env")
    add_wait_args(p)
    add_boot_args(p)
    p.add_argument("--no-boot", action="store_true",
                   help="claim the slot only; do not clone or boot a VM")
    p.add_argument("--json", action="store_true")
    p.set_defaults(fn=cmd_acquire)

    p = sub.add_parser("release", help="stop and delete the lane VM, free the slot")
    p.add_argument("--lane", default=os.environ.get("HABLA_VM_LANE"))
    p.add_argument("--vm", default=None)
    p.set_defaults(fn=cmd_release)

    p = sub.add_parser("heartbeat", help="extend a lane lease")
    p.add_argument("--lane", default=os.environ.get("HABLA_VM_LANE"))
    p.add_argument("--extend", type=int, default=DEFAULT_TTL_MINUTES,
                   help="minutes from now (default: 120)")
    p.set_defaults(fn=cmd_heartbeat)

    p = sub.add_parser("status", help="show lanes, queue, and VM slots in use")
    p.add_argument("--json", action="store_true")
    p.set_defaults(fn=cmd_status)

    p = sub.add_parser("gc", help="reap dead tickets and expired leases")
    p.set_defaults(fn=cmd_gc)

    p = sub.add_parser("run", help="acquire a lane, run a command, release")
    add_wait_args(p)
    add_boot_args(p)
    p.add_argument("command", nargs=argparse.REMAINDER)
    p.set_defaults(fn=lambda o: cmd_run(_strip_dashes(o)))

    opts = parser.parse_args(argv)
    return opts.fn(opts)


def _strip_dashes(opts):
    if opts.command and opts.command[0] == "--":
        opts.command = opts.command[1:]
    if not opts.command:
        raise SystemExit("vm-lane run: give a command after --")
    return opts


if __name__ == "__main__":
    sys.exit(main())
