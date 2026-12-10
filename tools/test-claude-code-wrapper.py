#!/usr/bin/env python3
"""Exercise a built wrapper without credentials or requests to Anthropic.

Windows: python tools/test-claude-code-wrapper.py --wrapper PATH.exe
POSIX:   python3 tools/test-claude-code-wrapper.py --wrapper PATH
Git Bash on Windows can test the POSIX wrapper with --shell PATH/TO/bash.exe.
"""

import argparse
import ctypes
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


CHILD = r'''
import json, os, subprocess, sys, time
if sys.argv[1] == "inspect":
    print(json.dumps({"args":sys.argv[2:], "cwd":os.getcwd(),
        "entrypoint":os.environ.get("CLAUDE_CODE_ENTRYPOINT"),
        "sentinel":os.environ.get("WRAPPER_TEST_SENTINEL")}))
elif sys.argv[1] == "streams":
    sys.stdout.buffer.write(sys.stdin.buffer.read())
    sys.stderr.buffer.write(b"stderr\x00\xff\r\n")
    sys.exit(37)
elif sys.argv[1] == "tree":
    child = subprocess.Popen([sys.executable, __file__, "sleep"])
    print(json.dumps([os.getpid(), child.pid]), flush=True)
    time.sleep(120)
else:
    time.sleep(120)
'''


def git_bash_checks(shell, wrapper):
    # Keep child programs inside MSYS: crossing from MSYS to native Python
    # otherwise tests its command-line conversion, not exec "$@".
    tricky = ["", "a b", 'literal"quote', "C:\\trailing\\", "&|<>^%!",
              '{"key":"x y"}', "snowman \u2603", "--not-a-wrapper-option"]
    wrapper = Path(wrapper).as_posix()
    env = dict(os.environ, CLAUDE_CODE_ENTRYPOINT="claude-vscode", WRAPPER_TEST_SENTINEL="preserve me")
    def run(arguments, payload=b""):
        script = "exec " + " ".join(shlex.quote(a) for a in [wrapper, *arguments])
        return subprocess.run([str(shell), "-c", script], input=payload,
                              capture_output=True, env=env, timeout=15)
    result = run(["/usr/bin/bash", "-c", 'printf "%s\\0" "$CLAUDE_CODE_ENTRYPOINT" "$WRAPPER_TEST_SENTINEL" "$@"', "child", *tricky])
    assert result.returncode == 0, result.stderr
    assert result.stdout.decode("utf-8").split("\0") == ["sdk-cli", "preserve me", *tricky, ""], result.stdout
    payload = bytes(range(256)) * 4096
    result = run(["/usr/bin/bash", "-c", "cat; printf 'stderr\\0\\377\\r\\n' >&2; exit 37"], payload)
    assert result.returncode == 37 and result.stdout == payload
    assert result.stderr == b"stderr\x00\xff\r\n", result.stderr
    result = run([])
    assert result.returncode == 64 and not result.stdout
    print("PASS: POSIX exec argument quoting, Unicode, environment, binary streams, exit code, missing argument")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wrapper", type=Path, required=True)
    parser.add_argument("--shell", type=Path)
    args = parser.parse_args()
    wrapper = str(args.wrapper.resolve())
    if args.shell and os.name == "nt":
        git_bash_checks(args.shell, wrapper)
        return
    prefix = [str(args.shell), wrapper] if args.shell else [wrapper]
    env = dict(os.environ, CLAUDE_CODE_ENTRYPOINT="claude-vscode",
               WRAPPER_TEST_SENTINEL="preserve me", MSYS_NO_PATHCONV="1")
    with tempfile.TemporaryDirectory(prefix="Claude wrapper space ") as work:
        child = Path(work) / "child with spaces.py"
        child.write_text(CHILD, encoding="utf-8")

        def run(*values, **kwargs):
            return subprocess.run(prefix + list(values), env=env, cwd=work,
                                  capture_output=True, timeout=15, **kwargs)

        tricky = ["", "a b", 'literal"quote', "C:\\trailing\\", "&|<>^%!",
                  '{"key":"x y"}', "snowman \u2603", "--not-a-wrapper-option"]
        result = run(sys.executable, str(child), "inspect", *tricky)
        assert result.returncode == 0, result.stderr
        observed = json.loads(result.stdout)
        assert observed["args"] == tricky, observed
        assert Path(observed["cwd"]).resolve() == Path(work).resolve()
        assert observed["entrypoint"] == "sdk-cli"
        assert observed["sentinel"] == "preserve me"
        assert result.stderr == b"", result.stderr

        payload = bytes(range(256)) * 4096
        result = run(sys.executable, str(child), "streams", input=payload)
        assert result.returncode == 37, result
        assert result.stdout == payload, "stdout or stdin was changed"
        assert result.stderr == b"stderr\x00\xff\r\n", result.stderr

        result = run()
        assert result.returncode == 64 and result.stdout == b""
        assert b"error: claude-code-wrapper:" in result.stderr
        result = run(str(Path(work) / "missing executable"))
        assert result.returncode != 0 and result.stdout == b""
        print("PASS: argument quoting, Unicode, cwd, environment, binary streams, exit code, launch failures")

        if os.name == "nt" and not args.shell:
            # Keep process handles open so termination checks cannot mistake
            # a reused PID for the process whose lifetime we are testing.
            kernel = ctypes.WinDLL("kernel32", use_last_error=True)
            kernel.OpenProcess.argtypes = [ctypes.c_uint32, ctypes.c_int, ctypes.c_uint32]
            kernel.OpenProcess.restype = ctypes.c_void_p
            kernel.WaitForSingleObject.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
            kernel.WaitForSingleObject.restype = ctypes.c_uint32
            kernel.CloseHandle.argtypes = [ctypes.c_void_p]
            handles = []
            process = subprocess.Popen(prefix + [sys.executable, str(child), "tree"],
                                       env=env, cwd=work, stdin=subprocess.PIPE,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                ids = json.loads(process.stdout.readline())
                for pid in ids:
                    handle = kernel.OpenProcess(0x100000, False, pid)  # SYNCHRONIZE
                    assert handle, ctypes.get_last_error()
                    handles.append(handle)
                process.kill()
                process.wait(timeout=5)
                assert all(kernel.WaitForSingleObject(handle, 5000) == 0 for handle in handles), "orphaned process"
                print("PASS: killing the Windows wrapper terminates Claude and its descendants")
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=5)
                for handle in handles:
                    kernel.CloseHandle(handle)
                for stream in (process.stdin, process.stdout, process.stderr):
                    stream.close()


if __name__ == "__main__":
    main()
