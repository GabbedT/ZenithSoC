"""Render independent batches of animated mesh poses with the SoC RTL simulator."""

from concurrent.futures import ThreadPoolExecutor
from math import cos, sin, tau
from pathlib import Path
import subprocess
import argparse
import zlib

import numpy as np

ROOT = Path(__file__).resolve().parents[3]
TEST = ROOT / "sw/test"
SIM = ROOT / "tb/verilator/obj_dir/Vzenith_tb_top"
OUTPUT = TEST / "out/gpu/mesh_video"
FRAME_BYTES = 320 * 240 * 3 // 2
COUNT = 300
BATCH = 20


def pose(index):
    """Combine rotation, tilt, perspective and a drifting centre in Q16.16."""
    angle = tau * index / COUNT
    c, s = cos(angle), sin(angle)
    tilt = 0.79 + 0.18 * cos(3 * angle)
    size = 17 + 2 * cos(2 * angle)
    matrix = [
        size * c / 160, -size * s * tilt / 160, 0, 0.22 * sin(2 * angle),
        size * s / 120, size * c * tilt / 120, 0, 0.08 * sin(3 * angle),
        0, 0, 1, 0,
        0, 0.035 * sin(2 * angle), 0, 1,
    ]
    return "{{" + ", ".join(str(round(x * 65536)) for x in matrix) + "}}"


def render(start):
    directory = OUTPUT / f"batch_{start:03d}"
    (directory / "out").mkdir(parents=True, exist_ok=True)
    matrices = ",\n".join(pose(i) for i in range(start, start + BATCH))
    (directory / "poses.h").write_text("constexpr Transform poses[] = {\n" + matrices + "\n};\n")
    with (directory / "build.log").open("w") as log:
        subprocess.run(["make", "-C", TEST, "build", "TEST=gpu", "CASE=mesh_video",
                        f"BUILD={directory}"], stdout=log, stderr=subprocess.STDOUT, check=True)

    command = [SIM, "+firmware=firmware.elf", "+boot=boot_rom.elf", "+notrace",
               "+max_cycles=30000000", "+framebuffer_dump=frames.raw",
               "+framebuffer_base=0x1000000", f"+framebuffer_bytes={BATCH * FRAME_BYTES}"]
    with (directory / "simulation.log").open("w") as log:
        subprocess.run(command, cwd=directory, stdout=log, stderr=subprocess.STDOUT, check=True)
    print(f"Rendered frames {start + 1} through {start + BATCH}", flush=True)


def frames():
    """Unpack the two RGB444 pixels in each little-endian 24-bit group."""
    seen = set()
    for start in range(0, COUNT, BATCH):
        directory = OUTPUT / f"batch_{start:03d}"
        if "[ZTB] PASS" not in (directory / "simulation.log").read_text():
            raise ValueError(f"RTL simulation failed in {directory}")

        raw = np.fromfile(directory / "frames.raw", dtype=np.uint8)
        for offset, frame in enumerate(raw.reshape(BATCH, FRAME_BYTES)):
            checksum = zlib.crc32(frame)
            if checksum in seen:
                raise ValueError(f"Repeated frame at index {start + offset}")
            seen.add(checksum)

            groups = frame.reshape(-1, 3).astype(np.uint16)
            pixels = np.empty(320 * 240, dtype=np.uint16)
            pixels[0::2] = groups[:, 0] | ((groups[:, 1] & 15) << 8)
            pixels[1::2] = (groups[:, 1] >> 4) | (groups[:, 2] << 4)
            if np.count_nonzero(pixels != 0x112) < 8000:
                raise ValueError(f"Missing mesh at index {start + offset}")
            rgb = (pixels[:, None] >> np.array([8, 4, 0], dtype=np.uint16)) & 15
            yield (rgb * 17).astype(np.uint8).tobytes()


def encode():
    """Scale each simulated pixel to a 4x4 block and encode at 30 fps."""
    video = ROOT / "tb/verilator/out/prisma-mesh.mp4"
    video.parent.mkdir(parents=True, exist_ok=True)
    command = [
        "gst-launch-1.0", "-q", "fdsrc", "fd=0", "!", "rawvideoparse",
        "format=rgb", "width=320", "height=240", "framerate=30/1",
        "!", "videoscale", "method=0", "!", "video/x-raw,width=1280,height=960",
        "!", "videoconvert", "!", "video/x-raw,format=I420", "!", "x264enc",
        "pass=qual", "quantizer=15", "!", "mp4mux", "faststart=true",
        "!", "filesink", "location=" + str(video.with_suffix(".tmp.mp4")),
    ]
    with subprocess.Popen(command, stdin=subprocess.PIPE) as encoder:
        for rgb in frames():
            encoder.stdin.write(rgb)
    if encoder.returncode:
        raise SystemExit("GStreamer could not encode the video")
    video.with_suffix(".tmp.mp4").replace(video)
    print(f"Saved {COUNT} distinct GPU frames to {video}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--encode-only", action="store_true")
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()
    if not args.encode_only:
        with ThreadPoolExecutor(max_workers=args.jobs) as workers:
            list(workers.map(render, range(0, COUNT, BATCH)))
    encode()
