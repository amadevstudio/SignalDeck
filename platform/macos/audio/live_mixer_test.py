"""Opt-in macOS test. Only taps a fresh silent afplay child. No route changes."""
import os
import pathlib
import subprocess
import tempfile
import time
import wave

bin_dir = pathlib.Path(__file__).resolve().parents[3] / "build/SignalDeck.app/Contents/MacOS"
audio = bin_dir / "sd-audio"
owner = str(os.getpid())


def call(op, *args):
    return subprocess.check_output([audio, op, owner, *map(str, args)], text=True, timeout=7).strip()


def expect(pid, gain):
    for _ in range(35):
        if call("mixer-gain", pid) == str(gain):
            return
        time.sleep(.1)
    raise AssertionError(call("mixer-status", pid))


def launch(path):
    child = subprocess.Popen(["/usr/bin/afplay", path])
    time.sleep(.6)
    return child


with tempfile.TemporaryDirectory() as temp:
    path = pathlib.Path(temp) / "silent.wav"
    with wave.open(str(path), "wb") as stream:
        stream.setparams((2, 2, 48000, 0, "NONE", "NONE"))
        stream.writeframes(bytes(48000 * 4 * 30))
    player = launch(path)
    try:
        worker = None
        for level in (98, 97, 96):
            call("app-set", player.pid, level)
            expect(player.pid, level)
            processes = subprocess.check_output(["ps", "-axo", "pid,ppid,command"], text=True)
            relays = [line.split()[0] for line in processes.splitlines()
                      if f"sd-audio-tap --experimental {player.pid} " in line]
            assert len(relays) == 1, relays
            worker = worker or relays[0]
            assert worker == relays[0]
            assert all(row.split("\t")[0] != worker for row in call("apps").splitlines())
            assert subprocess.call([audio, "mixer-set", owner, worker, "100"]) != 0
            print("active", player.pid, level, "relay", worker)
        call("app-set", player.pid, 100)
        expect(player.pid, 100)
        call("app-set", player.pid, 95)
        expect(player.pid, 95)
        player.terminate()
        player.wait(timeout=3)
        expect(player.pid, 100)
        player = launch(path)
        expect(player.pid, 100)
        print("Restored native output and verified fresh player", player.pid)
    finally:
        if player.poll() is None:
            player.terminate()
            player.wait(timeout=3)
        call("mixer-stop")
