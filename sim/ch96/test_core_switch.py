"""Run one daemon poll against mock board files. Never access physical RAM."""

import subprocess
import tempfile
from pathlib import Path


def check_switch(board, base, target, expected):
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        for file in (
            "C64_20260214.rbf", "C128_20251201.rbf", "C64_broken_ch96.rbf",
            "C64_20261113_ch96.rbf", "C64_20261222_ch96.rbf", "C128_20261222_ch96.rbf",
        ):
            (root / file).touch()
        (root / "model").write_bytes(board.encode() + b"\0")
        (root / "corename").write_text("C65")
        script = Path("scripts/mister/c65_core_switch.sh").read_text()
        # Stub devmem in the shell and replace all absolute daemon paths.
        mock = """
devmem() {
    addr=$(($1))
    echo "$addr $2 $3" >>log
    [ $# -eq 2 ] || return 0
    if [ "$addr" = "BASE" ]; then echo 0x47353643; else echo PAYLOAD; fi
}
""".replace("BASE", str(base)).replace("PAYLOAD", hex((1 << 16) | (target << 8) | 0x4F))
        for old, new in (
            ("/proc/device-tree/model", "model"), ("/tmp/CORENAME", "corename"),
            ("/media/fat/_Computer/", work + "/"), ("/dev/MiSTer_cmd", "result"),
            ("while :; do", "for n in 1; do"), ("sleep 1", ":"),
            ("CONF=/media/fat/linux/", "CONF="),
        ):
            assert old in script
            script = script.replace(old, new)
        (root / "switch").write_text(mock + script)
        subprocess.run(["sh", "switch", "daemon"], cwd=root, check=True, timeout=5)
        assert (root / "result").read_text().strip() == "load_core " + str(root / expected)
        accesses = (root / "log").read_text().splitlines()
        assert [int(line.split()[0]) for line in accesses] == [base, base + 4] * 2
        print("PASS", board, expected, hex(base))


if __name__ == "__main__":
    check_switch("Novetech Chameleon96", 0x191FF800, 64, "C64_20261222_ch96.rbf")
    check_switch("Novetech Chameleon96", 0x191FF800, 128, "C128_20261222_ch96.rbf")
    check_switch("DE10-Nano", 0x3FFFF800, 64, "C64_20260214.rbf")
