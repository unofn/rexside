#!/usr/bin/env python3
"""Fake coding agent for rexside tests. Never starts a real claude or codex.

It reports its state with Rex's Program Status Protocol (OSC 7501) and prints a few lines of output.

Modes:
  fake-agent.py cycle [--period S]
      Loop forever: working -> blocked(permission) -> done -> error -> idle, S seconds each (default 3).
  fake-agent.py script STATE[:SECONDS][,STATE[:SECONDS]...] [--exit]
      Run the states in order, then stay in the last one. STATE is idle, working, done, blocked or error;
      blocked may be written blocked/KIND (permission, question, auth). With --exit, quit (without
      reporting anything) once the last state's SECONDS are over, e.g. `script working:1 --exit` exits
      while still reported as working.
  fake-agent.py interactive [--log FILE] [--edit FILE] [--work S]
      Like a chat agent: reports idle, enables bracketed paste and reads raw keyboard input. Text typed
      or pasted is collected until Enter; each submission is appended to --log as one JSON line
      {"text": ...} (exactly what arrived, paste markers removed), then the agent reports working for
      --work seconds (default 1.5), appends a line to --edit if given (to make a "last round" change),
      prints a reply and reports done. A submission starting with "/block <msg>" reports blocked
      (kind question, that msg) instead, until the next submission.

Common options: --app NAME (default fake-agent), --msg TEXT (blocked message; in a one-state script, that state's),
  --flood N (first print N lines of CJK text, ~60 bytes each, then the line "TAIL-END 最后一行 N"),
  --title TEXT (first set the terminal's title to TEXT with OSC 2, as claude and codex do).
"""
import argparse
import base64
import json
import os
import select
import sys
import termios
import time
import tty

ESC = "\x1b"
ST = ESC + "\\"


def b64(text):
    return base64.b64encode(text.encode("utf-8")).decode("ascii")


def report(state, app, kind=None, msg=None):
    pairs = [f"state={state}", f"app={app}"]
    if kind:
        pairs.append(f"kind={kind}")
    if msg:
        pairs.append(f"msg={b64(msg)}")
    sys.stdout.write(f"{ESC}]7501;{':'.join(pairs)}{ST}")
    sys.stdout.flush()


def say(line):
    sys.stdout.write(line + "\r\n" if TTY_RAW else line + "\n")
    sys.stdout.flush()


TTY_RAW = False

MESSAGES = {
    "working": "正在改代码",
    "blocked": "要运行 npm test，允许吗？",
    "done": "改好了，等你看",
    "error": "测试失败了",
    "idle": "",
}


def run_state(state, seconds, args, step):
    kind = None
    if "/" in state:
        state, kind = state.split("/", 1)
    if state == "blocked" and not kind:
        kind = "permission"
    own = args.msg and (state == "blocked" or getattr(args, "single", False))
    msg = args.msg if own else MESSAGES.get(state) or None
    report(state, args.app, kind=kind, msg=msg)
    say(f"[{step}] {state}: {msg or ''}".rstrip())
    if seconds is None:
        while True:
            time.sleep(3600)
    end = time.time() + seconds
    while time.time() < end:
        time.sleep(min(0.5, max(0.0, end - time.time())))
        if state == "working":
            say(f"  … 处理第 {step} 步")


def cycle(args):
    order = ["working", "blocked", "done", "error", "idle"]
    step = 0
    while True:
        for s in order:
            step += 1
            run_state(s, args.period, args, step)


def script(args):
    parts = [p for p in args.states.split(",") if p]
    args.single = len(parts) == 1
    for i, p in enumerate(parts):
        name, _, secs = p.partition(":")
        last = i == len(parts) - 1
        run_state(name, float(secs) if secs else (None if last else 2.0), args, i + 1)
    if args.exit:
        return
    while True:
        time.sleep(3600)


def flood(n):
    out = sys.stdout
    for i in range(n):
        out.write(f"{i:06d} " + "中文字符测试" * 6 + "\n")
    out.write(f"TAIL-END 最后一行 {n}\n")
    out.flush()


def interactive(args):
    global TTY_RAW
    fd = sys.stdin.fileno()
    old = termios.tcgetattr(fd)
    tty.setraw(fd)
    TTY_RAW = True
    sys.stdout.write(ESC + "[?2004h")  # bracketed paste on
    report("idle", args.app)
    say("fake agent ready. type or paste, Enter to send.")
    buf = ""
    raw = b""
    carry = ""
    in_paste = False
    try:
        while True:
            r, _, _ = select.select([fd], [], [], 1.0)
            if not r:
                continue
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            raw += chunk
            # Decode what we can; keep an incomplete UTF-8 tail for the next read.
            try:
                text = raw.decode("utf-8")
                raw = b""
            except UnicodeDecodeError as e:
                text = raw[: e.start].decode("utf-8")
                raw = raw[e.start:]
            text = carry + text
            carry = ""
            # A paste marker can be split across reads: keep an unfinished one for the next read.
            for marker in (ESC + "[200~", ESC + "[201~"):
                for k in range(len(marker) - 1, 0, -1):
                    if text.endswith(marker[:k]):
                        carry = text[-k:]
                        text = text[:-k]
                        break
                if carry:
                    break
            i = 0
            while i < len(text):
                if text.startswith(ESC + "[200~", i):
                    in_paste = True
                    i += 6
                    continue
                if text.startswith(ESC + "[201~", i):
                    in_paste = False
                    i += 6
                    continue
                ch = text[i]
                i += 1
                if in_paste:
                    buf += "\n" if ch == "\r" else ch
                    continue
                if ch == "\x03":  # Ctrl-C
                    report("idle", args.app)
                    return
                if ch in ("\r", "\n"):
                    submit(buf, args)
                    buf = ""
                elif ch == "\x7f":
                    buf = buf[:-1]
                else:
                    buf += ch
    finally:
        sys.stdout.write(ESC + "[?2004l")
        termios.tcsetattr(fd, termios.TCSADRAIN, old)


def submit(text, args):
    if args.log:
        with open(args.log, "a", encoding="utf-8") as f:
            f.write(json.dumps({"text": text, "at": time.time()}, ensure_ascii=False) + "\n")
    if text.startswith("/block"):
        # Test hook: "/block <msg>" puts the agent into blocked (question) until the next submission.
        msg = text[len("/block"):].strip() or "要你决定"
        say(f"> 等你回答：{msg}")
        report("blocked", args.app, kind="question", msg=msg)
        return
    first = text.splitlines()[0] if text else ""
    say(f"> 收到 {len(text)} 个字符：{first[:40]}")
    report("working", args.app, msg=MESSAGES["working"])
    end = time.time() + args.work
    edited = False
    while time.time() < end:
        time.sleep(min(0.3, max(0.0, end - time.time())))
        if args.edit and not edited:
            with open(args.edit, "a", encoding="utf-8") as f:
                f.write(f"// change from round at {time.strftime('%H:%M:%S')}\n")
            edited = True
            say(f"  改了 {os.path.basename(args.edit)}")
    say("改好了。")
    report("done", args.app, msg=MESSAGES["done"])


def main():
    p = argparse.ArgumentParser()
    p.add_argument("mode", choices=["cycle", "script", "interactive"])
    p.add_argument("states", nargs="?", default="")
    p.add_argument("--period", type=float, default=3.0)
    p.add_argument("--app", default="fake-agent")
    p.add_argument("--msg")
    p.add_argument("--log")
    p.add_argument("--edit")
    p.add_argument("--work", type=float, default=1.5)
    p.add_argument("--exit", action="store_true")
    p.add_argument("--flood", type=int, default=0)
    p.add_argument("--title")
    args = p.parse_args()
    if args.title is not None:
        sys.stdout.write(f"{ESC}]2;{args.title}\x07")
        sys.stdout.flush()
    if args.flood:
        flood(args.flood)
    try:
        {"cycle": cycle, "script": script, "interactive": interactive}[args.mode](args)
    except KeyboardInterrupt:
        report("idle", args.app)


if __name__ == "__main__":
    main()
