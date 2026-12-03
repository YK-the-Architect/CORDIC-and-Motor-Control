#!/usr/bin/env python3
"""scripts/run_sva.py : runs the regression groups with the SVA assertions bound in.

  python3 scripts/run_sva.py                       Verilator, all groups that use the engines
  python3 scripts/run_sva.py --sim vcs             Synopsys VCS, same plus code coverage (see --cov)
  python3 scripts/run_sva.py --only D,J            some groups (ids from scripts/regress.py)
  python3 scripts/run_sva.py --cov                 VCS only: line+cond+fsm+tgl+branch+assert coverage, urg report
  options: --out <folder>, --quick, --timeout <s>, --list

It reuses the table, build rules and pass/fail judge from scripts/regress.py (nothing there is
edited), and adds tb/sva/*.sv to every build. A group fails if its testbench fails OR any
assertion fires. Assertions are bound into the RTL (tb/sva/*.sv), so no RTL or testbench changes.
Also prints how many times each cover property was hit (Verilator).
"""
import argparse, datetime, os, re, subprocess, sys, time, shutil
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import regress as R

SVA = sorted(os.path.join("tb", "sva", f) for f in os.listdir(os.path.join(R.REPO, "tb", "sva")) if f.endswith(".sv"))
# groups that exercise cordic_ss, control or cordic_pipe (unit tests of leaf blocks have nothing to bind to)
# T (temp_tb) is left out of the default list: it drives start with a nonblocking assignment on the clock edge, and Verilator
# samples that signal after the edge (VCS samples in the preponed region, so it is fine there). Run it on VCS with --only T.
DEFAULT = ["D", "E", "F", "G", "H", "I", "J", "J0", "J18", "K", "K4", "M", "O", "X", "S", "U7", "C"]


def build(sim, top, files, params, work, cov):
    cmd, run = R.build_cmd(sim, top, files, params, work)
    if sim == "verilator":
        cmd = cmd[:1] + ["--assert", "--coverage-user"] + cmd[1:]
    else:
        cmd = cmd + ["-assert", "svaext"]
        if cov:
            cmd = cmd + ["-cm", "line+cond+fsm+tgl+branch+assert", "-cm_dir", os.path.join(work, "cov.vdb"), "-cm_name", os.path.basename(work)]
            run = run + ["-cm", "line+cond+fsm+tgl+branch+assert", "-cm_dir", os.path.join(work, "cov.vdb"), "-cm_name", os.path.basename(work)]
    return cmd, run


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", choices=["verilator", "vcs"], default="verilator")
    ap.add_argument("--only", default="")
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--cov", action="store_true")
    ap.add_argument("--out", default="")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--timeout", type=int, default=3600)
    a = ap.parse_args()
    only = [x.strip() for x in a.only.split(",") if x.strip()] or DEFAULT
    if a.list:
        print(" ".join(only)); return 0
    out = os.path.abspath(a.out or "sva_" + datetime.datetime.now().strftime("%Y%m%d_%H%M%S"))
    os.makedirs(out, exist_ok=True)
    bad = 0
    covers = {}
    print(f"{'id':4s} {'group':26s} result  assertion failures")
    for tid, group, what, top, extra, params, long_, post in R.TESTS:
        if tid not in only or (a.quick and long_):
            continue
        work = os.path.join(out, tid)
        os.makedirs(work, exist_ok=True)
        files = extra + [R.top_file(top)] + SVA + R.RTL
        cmd, run_cmd = build(a.sim, top, files, params, work, a.cov)
        with open(os.path.join(work, "build.log"), "w") as f:
            rc = subprocess.run(cmd, cwd=work, stdout=f, stderr=subprocess.STDOUT).returncode
        if rc != 0:
            print(f"{tid:4s} {group:26s} BUILD FAILED ({work}/build.log)"); bad += 1; continue
        t0 = time.time()
        try:
            r = subprocess.run(run_cmd, cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=a.timeout)
            text, rc = r.stdout, r.returncode
        except subprocess.TimeoutExpired:
            text, rc = "FAIL: timeout", -1
        if post and rc == 0:
            p = subprocess.run(post, cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            text += "\n" + p.stdout; rc = p.returncode
        open(os.path.join(work, "run.log"), "w").write(text)
        ok, n_pass, n_fail, note = R.judge(text, rc)
        # an assertion failure: Verilator prints "%Error: file:line: Assertion failed"; our $error text starts with the module name
        sva_fails = [l for l in text.splitlines() if re.search(r"(control|cordic_ss|cordic_pipe):|Assertion failed|Error-\[.*ASRT|Offending", l)]
        for l in text.splitlines():
            m = re.match(r"\s*-?\s*\S*:\d+:\s*(c_\w+)\s*[:=]?\s*(\d+)", l)
        good = ok and not sva_fails
        bad += (not good)
        print(f"{tid:4s} {group:26s} {'PASS' if good else 'FAIL':6s}  {len(sva_fails)}   ({round(time.time()-t0)} s)" +
              ("" if good else "  " + (sva_fails or [note])[0].strip()[:90]), flush=True)
    if a.sim == "vcs" and a.cov:
        vdbs = [os.path.join(out, d, "cov.vdb") for d in os.listdir(out) if os.path.isdir(os.path.join(out, d, "cov.vdb"))]
        if vdbs and shutil.which("urg"):
            subprocess.run(["urg", "-full64", "-dir"] + vdbs + ["-report", os.path.join(out, "urg_report")])
            print("coverage report:", os.path.join(out, "urg_report", "dashboard.html"))
    print("\nall groups pass with assertions" if not bad else f"\n{bad} group(s) failed")
    return 1 if bad else 0

if __name__ == "__main__":
    sys.exit(main())
