#!/usr/bin/env python3
"""Runs ngspice over the netlists that the Swift cases export and writes reference.json."""

import json
import math
import pathlib
import subprocess
import sys
import tempfile

# 26.85 C is 300 K, the temperature behind the engine's thermal voltage.
OPTIONS = ".options temp=26.85 tnom=26.85 reltol=1e-5 abstol=1e-14 vntol=1e-9 gmin=1e-12\n"


def run(netlist, control, work):
    """Runs one deck, easing convergence if ngspice gives up part way through a transient."""
    picofarad = netlist.replace("NPN(", "NPN(CJE=1p CJC=1p ").replace("PNP(", "PNP(CJE=1p CJC=1p ").replace(" D(", " D(CJO=1p ")
    attempts = [netlist, netlist + ".options method=gear\n", picofarad + ".options method=gear\n"]
    for attempt in attempts:
        try:
            return run_once(attempt, control, work)
        except RuntimeError as error:
            last = error
    raise last


def run_once(netlist, control, work):
    deck = work / "deck.cir"
    deck.write_text(netlist + OPTIONS + ".control\nset numdgt=12\nset wr_singlescale\n" + control + "\n.endc\n.end\n")
    result = subprocess.run(["ngspice", "-b", str(deck)], capture_output=True, text=True, cwd=work, timeout=300)
    out = work / "out.txt"
    if not out.exists() or "aborted" in result.stdout + result.stderr:
        out.unlink(missing_ok=True)
        raise RuntimeError(result.stdout + result.stderr)
    rows = [[float(value) for value in line.split()] for line in out.read_text().split("\n") if line.strip()]
    out.unlink()
    return rows


def near_samples(rows, stop, frames):
    """Keeps only the rows the test can look at: those around each step the engine takes."""
    step = rows[1][0] - rows[0][0]
    window = stop / 1000
    reach = round(window / step) + 1
    keep = set()
    for frame in range(1, frames + 1):
        time = stop * frame / frames
        middle = round((time - rows[0][0]) / step)
        for index in range(max(middle - reach, 0), min(middle + reach + 1, len(rows))):
            if abs(rows[index][0] - time) <= window * 1.0001:
                keep.add(index)
    return [rows[index] for index in sorted(keep)]


def main():
    folder = pathlib.Path(sys.argv[1])
    references = {}
    failures = []
    for case in json.loads((folder / "index.json").read_text()):
        netlist = (folder / case["file"]).read_text()
        probes = case["probes"]
        vectors = " ".join(f"v({probe})" for probe in probes)
        with tempfile.TemporaryDirectory() as temp:
            work = pathlib.Path(temp)
            try:
                if case["kind"] == "op":
                    rows = run(netlist, f"op\nwrdata out.txt {vectors}", work)
                    x, values = [], [[rows[0][i + 1]] for i in range(len(probes))]
                elif case["kind"] == "tran":
                    stop = case["stop"]
                    step = stop / 4000
                    rows = run(netlist, f"tran {step} {stop * 1.001} 0 {step} uic\nlinearize\nwrdata out.txt {vectors}", work)
                    rows = near_samples(rows, stop, case["frames"])
                    x = [row[0] for row in rows]
                    values = [[row[i + 1] for row in rows] for i in range(len(probes))]
                else:
                    names = " ".join(f"db(v({probe}))" for probe in probes)
                    rows = run(netlist, f"ac dec {case['perDecade']} {case['start']} {case['stop']}\nwrdata out.txt {names}", work)
                    x = [row[0] for row in rows]
                    values = [[row[i + 1] for row in rows] for i in range(len(probes))]
            except Exception as error:
                failures.append(f"{case['name']}: {str(error)[-600:]}")
                continue
        references[case["name"]] = {
            "x": [float(f"{value:.9g}") for value in x],
            "values": [[float(f"{value:.6g}") for value in series] for series in values],
        }
    target = pathlib.Path(__file__).with_name("reference.json")
    target.write_text(json.dumps(references, separators=(",", ":")) + "\n")
    print(f"{len(references)} references written; {len(failures)} failed")
    print("\n".join(failures))
    if failures:
        sys.exit(1)


if __name__ == "__main__":
    main()
