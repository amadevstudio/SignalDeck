"""Controller protocol tests with fake tap executable; no CoreAudio writes or capture."""
import os, pathlib, shutil, subprocess, tempfile, time
root=pathlib.Path(__file__).resolve().parent
with tempfile.TemporaryDirectory(prefix='sd-mixer-test-') as d:
    helper=pathlib.Path(d)/'sd-audio'; shutil.copy2(root/'.build/sd-audio', helper)
    tap=pathlib.Path(d)/'sd-audio-tap'; tap.write_text('''#!/bin/sh
[ "$1" = --experimental ] || exit 2
printf 'gain %s\\n' "$3"
while read -r value; do printf 'gain %s\\n' "$value"; done
'''); tap.chmod(0o700)
    owner=os.getpid()
    targets=[subprocess.Popen(['sleep','30']) for _ in range(2)]
    def call(*args): return subprocess.check_output([str(helper),*map(str,args)],text=True,timeout=4).strip()
    def expect(pid,gain):
        for _ in range(40):
            if call('mixer-gain',owner,pid)==str(gain): return
            time.sleep(.05)
        raise AssertionError((pid,gain))
    try:
        a,b=[t.pid for t in targets]
        assert call('mixer-set',owner,a,100)=='restored'
        assert call('mixer-set',owner,a,40)=='starting'; expect(a,40)
        # Re-applying the already-active gain is an idempotent no-op (prevents
        # glitching existing audio processes when syncing a newly spawned sibling).
        assert call('mixer-set',owner,a,40)=='active'; expect(a,40)
        assert call('mixer-set',owner,b,40)=='starting'; expect(b,40); expect(a,40)
        assert call('mixer-set',owner,b,70)=='pending'; expect(b,70)
        assert call('mixer-set',owner,a,25)=='pending';expect(a,25);expect(b,70)
        assert call('mixer-set',owner,a,100)=='pending';expect(a,100);expect(b,70)
        targets[1].terminate();targets[1].wait();expect(b,100)
        assert call('mixer-stop',owner)=='';expect(a,100)
    finally:
        subprocess.run([str(helper),'mixer-stop',str(owner)],check=False)
        for t in targets:
            if t.poll() is None:t.terminate();t.wait()
print('Multi-app controller mock protocol passed')
