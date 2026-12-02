"""Pass one sign-in redirect from this machine's browser to an agent's login in a box.

The agent's login runs in the box with a stand-in browser that writes its sign-in URL to a
file. This script reads that URL, checks it, listens on this machine's localhost port from
its redirect_uri, and opens the URL here. When the browser comes back with the redirect,
only its OAuth values go into the box, in a new request. The browser only ever gets a fixed
page from this script, never anything from the box.

Usage: python3 -I login-forward.py <box> <claude|codex>
Loopback redirects: https://www.rfc-editor.org/rfc/rfc8252#section-7.3
"""

import errno
import http.server
import re
import select
import signal
import socket
import subprocess
import sys
import time
from urllib.parse import parse_qs, urlencode, urlsplit

GUEST_BIN = "/run/current-system/sw/bin"
URL_FILE = "/tmp/clanker-login-url"
URL_WAIT = 120
REDIRECT_WAIT = 240

# Sign-in hosts and redirect path of each agent.
#   Claude Code: redirect_uri http://localhost:<random port>/callback
#   Codex: https://github.com/openai/codex/blob/rust-v0.171.0/codex-rs/login/src/server.rs#L197
AGENTS = {
    "claude": ({"claude.ai", "claude.com", "platform.claude.com"}, "/callback"),
    "codex": ({"auth.openai.com"}, "/auth/callback"),
}
# The redirect values passed on to the box, and the characters they may hold.
PASSED = ("code", "state", "error", "error_description")
VALUE = re.compile(r"[A-Za-z0-9._~+/=:,()' -]{1,2048}")

child = None


def say(text):
    # The terminal is in raw mode while the login runs, so end lines with \r\n.
    sys.stderr.write(f"== {text}\r\n")
    sys.stderr.flush()


def in_box(box, args, timeout):
    """Runs a command in the box and returns its output; nothing is read from this terminal."""
    global child
    child = subprocess.Popen(
        ["sudo", "-n", "incus", "exec", "-T", box, "--", *args],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    )
    try:
        out, _ = child.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        child.kill()
        out, _ = child.communicate()
    child = None
    return out


def stop(*_):
    if child is not None:
        child.kill()
    sys.exit(1)


def check_url(raw, agent):
    """Returns (url, redirect host, port) when the URL is a sign-in page of the agent."""
    hosts, path = AGENTS[agent]
    url = raw.strip()
    if len(url) > 8192 or not re.fullmatch(r"[\x21-\x7e]+", url):
        return None
    try:
        page = urlsplit(url)
        if page.scheme != "https" or page.netloc not in hosts or page.fragment:
            return None
        redirects = parse_qs(page.query, keep_blank_values=True).get("redirect_uri", [])
        if len(redirects) != 1:
            return None
        back = urlsplit(redirects[0])
        host, port = back.hostname, back.port
    except ValueError:
        return None
    if (
        back.scheme != "http"
        or host not in ("localhost", "127.0.0.1")
        or port is None
        or not 1024 <= port <= 65535
        or back.netloc != f"{host}:{port}"
        or back.path != path
        or back.query
        or back.fragment
    ):
        return None
    return url, host, port


def main():
    box, agent = sys.argv[1], sys.argv[2]
    signal.signal(signal.SIGTERM, stop)
    path = AGENTS[agent][1]

    # head -c caps what the box can send back.
    raw = in_box(
        box,
        [
            f"{GUEST_BIN}/bash",
            "-c",
            'for _ in $(seq "$2"); do [ -s "$1" ] && exec head -c 8193 "$1"; sleep 1; done',
            "_",
            URL_FILE,
            str(URL_WAIT),
        ],
        URL_WAIT + 10,
    )
    checked = check_url(raw.decode("ascii", "replace"), agent)
    if checked is None:
        say("No sign-in URL to open here; use the link the box printed.")
        return 1
    url, host, port = checked

    done = {}

    def pass_on(values):
        target = f"{path}?{urlencode(values)}"
        # A new request with only the redirect values; the box's answer never reaches the browser.
        out = in_box(
            box,
            [
                f"{GUEST_BIN}/bash",
                "-c",
                'exec 3<>"/dev/tcp/127.0.0.1/$1" || exit 1\n'
                'printf "GET %s HTTP/1.0\\r\\nHost: %s:%s\\r\\nConnection: close\\r\\n\\r\\n" "$2" "$3" "$1" >&3\n'
                "head -c 512 <&3",
                "_",
                str(port),
                target,
                host,
            ],
            30,
        )
        status = re.match(rb"HTTP/1\.[01] ([0-9]{3})", out)
        return status is not None and status.group(1)[:1] in (b"2", b"3")

    class Redirect(http.server.BaseHTTPRequestHandler):
        timeout = 5

        def do_GET(self):
            asked = urlsplit(self.path)
            if self.headers.get("Host") not in (f"localhost:{port}", f"127.0.0.1:{port}", f"[::1]:{port}"):
                return self.answer(400, "Unexpected request.")
            if asked.path != path:
                return self.answer(404, "This is not the sign-in redirect.")
            query = parse_qs(asked.query, keep_blank_values=True)
            values = {}
            for key in PASSED:
                given = query.get(key, [])
                if len(given) > 1 or (given and not VALUE.fullmatch(given[0])):
                    return self.answer(400, "Unexpected sign-in redirect.")
                if given:
                    values[key] = given[0]
            if "state" not in values or ("code" not in values and "error" not in values):
                return self.answer(400, "Unexpected sign-in redirect.")
            done["ok"] = pass_on(values) and "error" not in values
            if done["ok"]:
                say(f"Sign-in passed to {box}.")
                return self.answer(200, f"Sign-in passed to {box}. You can close this tab.")
            say(f"The sign-in did not complete in {box}; see its output.")
            return self.answer(200, "The sign-in did not complete. Check the terminal.")

        def answer(self, status, text):
            body = (text + "\n").encode()
            self.send_response(status)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Security-Policy", "default-src 'none'")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    class Listener(http.server.HTTPServer):
        allow_reuse_address = False

    class Listener6(Listener):
        address_family = socket.AF_INET6

    # Browsers may try ::1 first for localhost, so listen on both, or not at all.
    listeners = []
    for kind, address in ((Listener, "127.0.0.1"), (Listener6, "::1")):
        try:
            listeners.append(kind((address, port), Redirect))
        except OSError as e:
            if kind is Listener6 and e.errno in (errno.EADDRNOTAVAIL, errno.EAFNOSUPPORT):
                continue
            say(f"Port {port} is in use on this machine; use the link the box printed.")
            return 1

    say(f"Opening the sign-in page in this machine's browser for {box}.")
    try:
        subprocess.Popen(
            ["xdg-open", url],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        say("Could not open a browser here; use the link the box printed.")
        return 1

    deadline = time.monotonic() + REDIRECT_WAIT
    while "ok" not in done and time.monotonic() < deadline:
        ready, _, _ = select.select(listeners, [], [], 1)
        for listener in ready:
            listener.handle_request()
    for listener in listeners:
        listener.server_close()
    if "ok" not in done:
        say("No sign-in redirect came; use the link the box printed.")
    return 0 if done.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
