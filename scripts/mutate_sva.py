#!/usr/bin/env python3
"""scripts/mutate_sva.py : mutation test of the assertions.

Takes a COPY of rtl/, injects one deliberate bug at a time, and runs the relevant testbenches
twice: (a) as the repo ships (testbench checks only), (b) with the SVA files bound in.
Prints which bugs the existing testbenches catch, which the assertions catch, and which assertion
fired first. A bug caught by neither is a hole to close. The repo's rtl/ is never modified.

  python3 scripts/mutate_sva.py [--only name1,name2] [--out folder] [--list]
Verilator only (needs --assert); takes a few minutes.
"""
import argparse, os, re, shutil, subprocess, sys, datetime
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import regress as R

SVA = sorted(os.path.join(R.REPO, "tb", "sva", f) for f in os.listdir(os.path.join(R.REPO, "tb", "sva")) if f.endswith(".sv"))
CTRL_TESTS = ["tb_control", "tb_rotation", "tb_vectoring", "tb_linear"]
PIPE_TESTS = ["tb_pipeline"]

# name, file, old text, new text, tests, what the bug is
M = [
 ("ctl_ready_low_done", "control.sv", "out_valid = 1;\n                ready = 1;", "out_valid = 1;\n                ready = 0;", CTRL_TESTS, "ready low in the out_valid clock (no back to back)"),
 ("ctl_exe_short", "control.sv", "if (i == ITER - 1) next_state", "if (i == ITER - 2) next_state", CTRL_TESTS, "EXE ends one iteration early"),
 ("ctl_vec_sigma_inv", "control.sv", "else                         sigma = y_msb;", "else                         sigma = ~y_msb;", CTRL_TESTS, "vectoring direction inverted"),
 ("ctl_rot_sigma_inv", "control.sv", "sigma = ~z_msb;", "sigma = z_msb;", CTRL_TESTS, "rotation direction inverted"),
 ("ctl_cnt_restart", "control.sv", "next_i = i + 1;", "next_i = start ? '0 : i + 1;", CTRL_TESTS, "a start during EXE restarts the counter"),
 ("ctl_scale_linear", "control.sv", "if(mode_cl_reg == CIRCULAR) scale_en = 1;", "scale_en = 1;", CTRL_TESTS, "gain correction also applied in linear mode"),
 ("ctl_live_mode", "control.sv", "next_mode_cl_reg = mode_cl_reg;\n        next_mode_rv_reg = mode_rv_reg;\n        init = 0;", "next_mode_cl_reg = mode_cl ? LINEAR : CIRCULAR;\n        next_mode_rv_reg = mode_rv_reg;\n        init = 0;", CTRL_TESTS, "mode_cl read live, not latched at start"),
 ("ctl_en_idle", "control.sv", "IDLE : begin\n                ready = 1;", "IDLE : begin\n                ready = 1;\n                en = 1;", CTRL_TESTS, "lane enable stuck high in IDLE"),
 ("ctl_lin_from_0", "control.sv", "next_i = mode_cl ? 1 : 0;\n                    init = 1;\n                    en = 1;\n                end                \n            end", "next_i = 0;\n                    init = 1;\n                    en = 1;\n                end                \n            end", CTRL_TESTS, "linear mode starts at i = 0 (first start only)"),
 ("ss_ovf_not_cleared", "cordic_ss.sv", "else if (init) ovf_hold <= div_bad;", "else if (init) ovf_hold <= ovf_hold | div_bad;", CTRL_TESTS, "ovf not cleared by the next start"),
 ("ss_ovf_not_sticky", "cordic_ss.sv", "else           ovf_hold <= ovf_hold | (en & lane_ovf) | (out_valid & sat);", "else           ovf_hold <= (en & lane_ovf) | (out_valid & sat);", CTRL_TESTS, "ovf drops after one clock"),
 ("ss_div_gt", "cordic_ss.sv", "(mag(y_in) >= mag(x_in))", "(mag(y_in) > mag(x_in))", CTRL_TESTS, "divide range off by one (abs(y) = abs(x) not flagged)"),
 ("dp_atan_stuck", "datapath.sv", ".sel1($signed(atan_tbl[i]))", ".sel1($signed(atan_tbl[0]))", CTRL_TESTS, "angle table always entry 0"),
 ("dp_shift_zero", "datapath.sv", ".data_in(x), .shift_amt(i)", ".data_in(x), .shift_amt('0)", CTRL_TESTS, "x shifter never shifts"),
 ("dp_no_fold", "datapath.sv", "assign fold = !mode_cl && (", "assign fold = 1'b0 && (", CTRL_TESTS, "180 degree fold removed"),
 ("dp_zhold_off", "datapath.sv", "if (rst) zhold <= 1'b0;\n        else if (init) zhold <= !mode_cl && mode_rv && (x_in == '0) && (y_in == '0);", "if (rst) zhold <= 1'b0;\n        else if (init) zhold <= 1'b0;", CTRL_TESTS, "zero vector hold removed"),
 ("ec_gain_low", "error_correction.sv", "0.6072529", "0.6072", CTRL_TESTS, "gain constant K with 4 digits (small error)"),
 ("pipe_no_stall", "cordic_pipe.sv", "assign adv = !s_v;", "assign adv = 1'b1;", PIPE_TESTS, "ranks keep moving while the consumer stalls"),
 ("pipe_ready_high", "cordic_pipe.sv", "assign in_ready  = adv;", "assign in_ready  = 1'b1;", PIPE_TESTS, "in_ready stuck high"),
 ("pipe_skid_ignored", "cordic_pipe.sv", "m_q <= s_v ? s_q : res_d;", "m_q <= res_d;", PIPE_TESTS, "skid entry never refills the output"),
 ("pipe_valid_loss", "cordic_pipe.sv", "m_v <= s_v || push || (m_v && !out_ready);", "m_v <= s_v || push;", PIPE_TESTS, "result dropped when stalled"),
 ("pipe_tag_zero", "cordic_pipe.sv", "cs_d.tag = ls.tag;", "cs_d.tag = '0;", PIPE_TESTS, "tag lost in the output stage"),
 ("pipe_valid_bypass", "cordic_pipe.sv", "assign v_d[i + 1]  = v_q[i];", "assign v_d[i + 1]  = v_d[i];", PIPE_TESTS, "valid bypasses the rank registers (arrives early)"),
 ("pipe_skid_noparks", "cordic_pipe.sv", "if (m_v && !out_ready && push)            s_q <= res_d;", "if (1'b0)            s_q <= res_d;", PIPE_TESTS, "in flight result not parked in the skid entry"),
]


def run(sim_files, top, work, tbtext_filter):
    os.makedirs(work, exist_ok=True)
    cmd = ["verilator", "--binary", "--timing", "--assert", "-O1", "-Wno-fatal", "-Wno-lint", "-Wno-style", "--build-jobs", "2",
           "-MAKEFLAGS", "CFG_CXXFLAGS_PCH_I=-include", "-I" + os.path.join(R.REPO, "tb"), "--top-module", top, "-Mdir", "obj"] + sim_files
    b = subprocess.run(cmd, cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if b.returncode != 0:
        return "BUILD", b.stdout[-300:]
    try:
        r = subprocess.run([os.path.join(work, "obj", "V" + top)], cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=900)
        return r.returncode, r.stdout
    except subprocess.TimeoutExpired:
        return -1, "FAIL timeout"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="")
    ap.add_argument("--out", default="")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()
    if a.list:
        for m in M: print(f"{m[0]:20s} {m[5]}")
        return 0
    only = {x for x in a.only.split(",") if x}
    out = os.path.abspath(a.out or "mut_" + datetime.datetime.now().strftime("%Y%m%d_%H%M%S"))
    rows = []
    for name, fn, old, new, tests, what in M:
        if only and name not in only: continue
        mdir = os.path.join(out, name, "rtl")
        shutil.copytree(os.path.join(R.REPO, "rtl"), mdir, dirs_exist_ok=True)
        src = open(os.path.join(mdir, fn)).read()
        if src.count(old) != 1:
            print(f"{name}: pattern found {src.count(old)} times in {fn}, skipping (RTL changed?)"); continue
        open(os.path.join(mdir, fn), "w").write(src.replace(old, new))
        rtl = sorted(os.path.join(mdir, f) for f in os.listdir(mdir) if f.endswith(".sv"))
        tb_caught = sva_caught = False
        first = ""
        who_tb, who_sva = [], []
        for top in tests:
            tbf = os.path.join(R.REPO, R.top_file(top))
            extra = []
            # tb only (as the repo ships)
            rc, text = run([tbf] + rtl, top, os.path.join(out, name, top + "_tb"), None)
            ok, _, nf, note = R.judge(text, rc if rc != "BUILD" else 1)
            if rc == "BUILD" or not ok:
                tb_caught = True; who_tb.append(top.replace("tb_", ""))
            # with assertions
            rc, text = run([tbf] + SVA + rtl, top, os.path.join(out, name, top + "_sva"), None)
            lines = [l for l in text.splitlines() if re.search(r"(control|cordic_ss|cordic_pipe): ", l)]
            if lines:
                sva_caught = True; who_sva.append(top.replace("tb_", ""))
                if not first:
                    first = re.sub(r"^.*?(control|cordic_ss|cordic_pipe): ", r"\1: ", lines[0]).strip()
        rows.append((name, what, tb_caught, ",".join(who_tb), sva_caught, ",".join(who_sva), first))
        print(f"{name:20s} tb:{'CAUGHT' if tb_caught else 'missed':6s} sva:{'CAUGHT' if sva_caught else 'missed':6s}  {first[:80]}", flush=True)
    with open(os.path.join(out, "mutation_results.md"), "w") as f:
        f.write("| Injected bug | Testbench alone | With assertions | First assertion that fired |\n|---|---|---|---|\n")
        for name, what, tc, wt, sc, ws, first in rows:
            f.write(f"| {what} | {'caught (' + wt + ')' if tc else 'MISSED'} | {'caught (' + ws + ')' if sc else 'missed'} | {first} |\n")
        n = len(rows)
        f.write(f"\n{n} bugs: testbenches alone caught {sum(r[2] for r in rows)}, assertions caught {sum(r[4] for r in rows)}, either {sum(r[2] or r[4] for r in rows)}.\n")
    print(f"\n{len(rows)} bugs. testbenches alone: {sum(r[2] for r in rows)}, assertions: {sum(r[4] for r in rows)}, either: {sum(r[2] or r[4] for r in rows)}")
    print("table:", os.path.join(out, "mutation_results.md"))

if __name__ == "__main__":
    sys.exit(main())
