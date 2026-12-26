"""Install the local review mirror on the management Mac after a signed first run."""
from pathlib import Path
import os
import plistlib
import shutil
import subprocess

from mirror import ROOT

if not (ROOT / ".git").is_dir():
    raise SystemExit("Run mirror.py with a configured Git signing identity first")
os.umask(0o077)
label = "com.biziops.schema-mirror"
folder = ROOT.parent / label
folder.mkdir(mode=0o700, exist_ok=True)
script = folder / "mirror.py"
shutil.copyfile(Path(__file__).with_name("mirror.py"), script)
plist = Path.home() / "Library/LaunchAgents" / (label+".plist")
plist.write_bytes(plistlib.dumps(dict(
    Label=label, ProgramArguments=["/usr/bin/python3", "-I", str(script)],
    EnvironmentVariables={"PATH":"/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"},
    StartInterval=3600, RunAtLoad=True, ProcessType="Background",
    StandardOutPath=str(folder/"status.log"), StandardErrorPath=str(folder/"error.log"))))
domain = "gui/"+str(os.getuid())
subprocess.run(["launchctl","bootout",domain+"/"+label],check=False,stderr=subprocess.DEVNULL)
subprocess.run(["launchctl","bootstrap",domain,str(plist)],check=True)
