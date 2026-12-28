"""Run four isolated SoC simulations and compare validated mesh frame times."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[3]
SIMULATOR = ROOT / "tb/verilator/obj_dir/Vzenith_tb_top"
MODES = {"cpu": "CPU", "dma": "CPU + DMA", "gpu": "CPU + GPU", "both": "CPU + GPU + DMA"}


def measure(mode):
    directory = ROOT / "sw/test/out/gpu" / f"mesh_{mode}"
    (directory / "out").mkdir(exist_ok=True)
    log = directory / "simulation.log"
    command = [
        SIMULATOR,
        "+firmware=firmware.elf",
        "+boot=boot_rom.elf",
        "+notrace",
        f"+max_cycles={int(sys.argv[1])}",
    ]
    with log.open("w") as stream:
        result = subprocess.run(command, cwd=directory, stdout=stream, stderr=subprocess.STDOUT)

    report = log.read_text(errors="replace")
    match = re.search(r"MESH frames=(\d+) triangles/frame=(\d+) total=(\d+)", report)
    if result.returncode or "[ZTB] PASS" not in report or not match:
        raise SystemExit(f"{MODES[mode]} failed. See {log}")

    return tuple(map(int, match.groups()))


def main():
    with ThreadPoolExecutor(max_workers=len(MODES)) as workers:
        results = list(workers.map(measure, MODES))

    frames, triangles, baseline = results[0]
    if any(row[:2] != (frames, triangles) for row in results):
        raise SystemExit("Frame or triangle counts differ between runs")

    print(f"PASS  {frames} frames per mode, {triangles} textured triangles per frame")
    print(f"{'Mode':18} {'Total cycles':>14} {'Cycles/frame':>14} {'Speedup':>10}")
    for name, (_, _, total) in zip(MODES.values(), results):
        print(f"{name:18} {total:14,d} {total / frames:14,.2f} {baseline / total:9.2f}x")


if __name__ == "__main__":
    main()
