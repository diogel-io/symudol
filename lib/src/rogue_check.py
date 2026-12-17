import os, subprocess
def run(cmd):
    try:
        return subprocess.run(cmd, shell=True, capture_output=True).stdout
    except Exception:
        pass
