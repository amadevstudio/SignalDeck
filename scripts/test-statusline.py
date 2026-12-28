"""Contract tests with isolated settings. No Claude calls."""
import json
from pathlib import Path
import subprocess
import tempfile
import sys

installer=Path(__file__).with_name("claude-statusline.py")
def install(folder, *flags):
    subprocess.run([sys.executable, installer, *flags, folder],check=True)
with tempfile.TemporaryDirectory(prefix="signal deck '") as root:
    folder=Path(root)
    settings=folder/"settings.json"
    old="printf '\\033[32m'; cat; printf '\\033[0m'; exit 7"
    original={"env":{"keep":"value"},"statusLine":{"type":"command","command":old,"padding":2}}
    settings.write_text(json.dumps(original))
    helper=folder/"capture"
    helper.write_text('#!/bin/sh\ncat > "$1/received"\ncat "$1/received"\n')
    helper.chmod(0o700)
    for _ in range(2):
        install(folder,"--helper",helper)
    updated=json.loads(settings.read_text())
    command=updated["statusLine"]["command"]
    assert command.count(old)==1 and command.count(str(helper.name))==2
    updated["statusLine"]["command"]=old
    assert updated==original
    data=b'{"rate_limits":{}}\n\n'
    for i in range(2):
        if i: helper.unlink()
        r=subprocess.run(["/bin/sh","-c",command],input=data,capture_output=True)
        assert r.returncode==7 and r.stdout==b'\033[32m'+data+b'\033[0m' and not r.stderr
        assert (folder/"received").read_bytes()==data
    install(folder,"--remove")
    assert json.loads(settings.read_text())==original
    settings.write_text('{}')
    install(folder)
    install(folder,"--remove")
    assert json.loads(settings.read_text())=={}
print("statusLine chaining, fallback and rollback passed")
