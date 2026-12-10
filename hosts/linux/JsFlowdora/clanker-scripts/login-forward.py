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
import os
import re
import select
import signal
import socket
import socketserver
import subprocess
import sys
import time
from urllib.parse import parse_qs, quote, urlencode, urlsplit

GUEST_BIN = "/run/current-system/sw/bin"
URL_FILE = "/tmp/clanker-login-url"
# Both waits together stay under sudo's default 5 minute ticket, which each sudo call renews.
URL_WAIT = 30
REDIRECT_WAIT = 240

# Each agent's sign-in request. The URL opened here is built from these values; from the
# box it takes only the PKCE challenge, the state, the redirect port and, for Claude, its
# scopes within the list below. So a box cannot get this browser to approve another app,
# wider access, or anything else.
#   Claude Code (closed source; as seen in 2.1.x): the scopes are those its subscription
#   sign-in asks for, and a new one is refused until it is added here; the redirect is
#   http://localhost:<random port>/callback.
#   Codex: https://github.com/openai/codex/blob/rust-v0.171.0/codex-rs/login/src/server.rs#L580-L620
#   (client: auth/manager.rs#L1897). Its login ends only when its /success page is
#   loaded (server.rs#L474, #L503-L515).
AGENTS = {
    "claude": {
        "pages": {("claude.com", "/cai/oauth/authorize"), ("claude.ai", "/oauth/authorize")},
        "fixed": {
            "code": "true",
            "client_id": "9d1c250a-e61b-44d9-88ed-5944d1962f5e",
            "response_type": "code",
        },
        "scopes": {
            "org:create_api_key",
            "org:desktop_config",
            "user:profile",
            "user:inference",
            "user:sessions:claude_code",
            "user:mcp_servers",
            "user:file_upload",
            "user:plugins",
            "user:privacy_consents:write",
            "user:projects:read",
            "user:projects:write",
        },
        # A Claude Code sign-in asks for these; an inference-only (long-lived token) one does not.
        "needs": {"user:inference", "user:profile", "user:sessions:claude_code"},
        "redirect_host": "localhost",
        "callback": "/callback",
        "state_suffixes": ("",),
        "finish": None,
    },
    "codex": {
        "pages": {("auth.openai.com", "/oauth/authorize")},
        "fixed": {
            "response_type": "code",
            "client_id": "app_EMoamEEZ73f0CkXaXp7hrann",
            "scope": "openid profile email offline_access api.connectors.read api.connectors.invoke",
            "id_token_add_organizations": "true",
            "codex_cli_simplified_flow": "true",
            "originator": "codex_cli_rs",
        },
        "scopes": None,
        "redirect_host": "127.0.0.1",
        "callback": "/auth/callback",
        # The returned state may carry one known suffix (login/src/callback_params.rs#L1).
        "state_suffixes": ("", ".onboarding_entrypoint=life_sciences"),
        "finish": "/success",
    },
}
# The only parameters a sign-in URL from the box may carry.
REQUEST_KEYS = {"redirect_uri", "scope", "code_challenge", "code_challenge_method", "state"}
CHALLENGE = re.compile(r"[A-Za-z0-9_-]{43}")
# The redirect values passed on to the box, and the characters they may hold.
PASSED = ("code", "state", "error")
VALUE = re.compile(r"[A-Za-z0-9._~+/=-]{1,2048}")
# Names that may be shown when a request is refused.
NAME = re.compile(r"[A-Za-z0-9_.:-]{1,64}")

child = None


def say(text):
    sys.stderr.write(f"== {text}\n")
    sys.stderr.flush()


def in_box(box, args, timeout, limit):
    """Runs a command in the box; returns (sudo did not fail, at most `limit` bytes of output).

    The box controls the output, so reading stops at the limit or the timeout, whichever
    comes first, without waiting for the box to close it. Nothing reads this terminal.
    """
    global child
    # timeout stops incus exec on this machine even if the box ignores the signal. In the
    # box it runs as the agent user, with the system PATH that incus exec does not set.
    child = subprocess.Popen(
        ["sudo", "-n", "timeout", "-k", "2", str(timeout + 2), "incus", "exec", "-T", box, "--",
         f"{GUEST_BIN}/runuser", "-u", "clanker", "--", f"{GUEST_BIN}/env", f"PATH={GUEST_BIN}", *args],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env={**os.environ, "LC_ALL": "C"},
    )
    out = b""
    deadline = time.monotonic() + timeout
    fd = child.stdout.fileno()
    while len(out) < limit:
        left = deadline - time.monotonic()
        if left <= 0 or not select.select([fd], [], [], left)[0]:
            break
        part = os.read(fd, limit - len(out))
        if not part:
            break
        out += part
    # sudo may not pass on a signal from its own process group, so it is killed; timeout
    # then ends what it started in time.
    try:
        child.wait(timeout=1)
    except subprocess.TimeoutExpired:
        child.kill()
        child.wait()
    # Only what is already there: a process left in the box may hold the pipe open.
    errors = b""
    if select.select([child.stderr], [], [], 0)[0]:
        errors = os.read(child.stderr.fileno(), 4096)
    child.stdout.close()
    child.stderr.close()
    child = None
    return not errors.startswith(b"sudo:"), out


def stop(*_):
    if child is not None:
        child.kill()
    sys.exit(1)


class Refused(Exception):
    """A sign-in request that is not opened; the text names the check, never box data."""


def check_url(raw, agent):
    """Returns (URL to open, redirect host, port, state) for the agent's sign-in."""
    spec = AGENTS[agent]
    url = raw.strip()
    if not url:
        raise Refused("the box gave no sign-in URL")
    if len(url) > 8192 or not re.fullmatch(r"[\x21-\x7e]+", url):
        raise Refused("the URL is too long or not printable ASCII")
    try:
        page = urlsplit(url)
        query = parse_qs(page.query, keep_blank_values=True, strict_parsing=True)
        back = urlsplit(query["redirect_uri"][0])
        host, port = back.hostname, back.port
    except (ValueError, KeyError):
        raise Refused("the URL or its redirect_uri does not parse") from None
    if page.scheme != "https" or (page.netloc, page.path) not in spec["pages"] or page.fragment:
        raise Refused("the sign-in page is not a known one")
    if any(len(values) != 1 for values in query.values()):
        raise Refused("a parameter is repeated")
    extra = set(query) - REQUEST_KEYS - set(spec["fixed"])
    if extra:
        raise Refused("unknown parameters: " + " ".join(sorted(k for k in extra if NAME.fullmatch(k))))
    for key, value in spec["fixed"].items():
        if query.get(key, [value]) != [value]:
            raise Refused(f"{key} is not the expected value")
    if (
        query.get("code_challenge_method") != ["S256"]
        or not CHALLENGE.fullmatch(query.get("code_challenge", [""])[0])
        or not VALUE.fullmatch(query.get("state", [""])[0])
    ):
        raise Refused("the PKCE challenge or state is not as expected")
    if (
        back.scheme != "http"
        or host != spec["redirect_host"]
        or port is None
        or not 1024 <= port <= 65535
        or back.netloc != f"{host}:{port}"
        or back.path != spec["callback"]
        or back.query
        or back.fragment
    ):
        raise Refused("the redirect is not the agent's own local one")
    request = dict(spec["fixed"])
    if spec["scopes"] is not None:
        if not query.get("scope", [""])[0]:
            raise Refused("no scopes")
        scopes = query.get("scope", [""])[0].split(" ")
        unknown = set(scopes) - spec["scopes"]
        if unknown:
            raise Refused("unknown scopes: " + " ".join(sorted(x for x in unknown if NAME.fullmatch(x))))
        if not spec["needs"] <= set(scopes):
            raise Refused("the scopes are not those of a normal sign-in")
        request["scope"] = " ".join(scopes)
    state = query["state"][0]
    request.update(
        redirect_uri=f"http://{host}:{port}{spec['callback']}",
        code_challenge=query["code_challenge"][0],
        code_challenge_method="S256",
        state=state,
    )
    opened = f"https://{page.netloc}{page.path}?{urlencode(request, quote_via=quote)}"
    return opened, host, port, state


def main():
    if len(sys.argv) != 3 or not re.fullmatch(r"[A-Za-z0-9-]+", sys.argv[1]) or sys.argv[2] not in AGENTS:
        say("Usage: login-forward.py <box> <claude|codex>")
        return 2
    box, agent = sys.argv[1], sys.argv[2]
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    spec = AGENTS[agent]

    sudo_ok, raw = in_box(
        box,
        [
            f"{GUEST_BIN}/bash",
            "-c",
            'for _ in $(seq "$2"); do [ -s "$1" ] && exec head -c 8193 "$1"; sleep 1; done',
            "_",
            URL_FILE,
            str(URL_WAIT),
        ],
        URL_WAIT + 5,
        8193,
    )
    try:
        if not sudo_ok:
            raise Refused("sudo failed")
        url, host, port, state = check_url(raw.decode("ascii", "replace"), agent)
    except Refused as why:
        say(f"Sign-in request refused ({why}); nothing was opened. Press Ctrl+C.")
        return 1

    def ask_box(target):
        """Sends one fixed GET to the agent's login in the box; returns the HTTP status class."""
        sudo_ok, out = in_box(
            box,
            [
                f"{GUEST_BIN}/bash",
                "-c",
                'exec 3<>"/dev/tcp/$3/$1" || exit 1\n'
                'printf "GET %s HTTP/1.0\\r\\nHost: %s:%s\\r\\nConnection: close\\r\\n\\r\\n" "$2" "$3" "$1" >&3\n'
                "head -c 512 <&3",
                "_",
                str(port),
                target,
                host,
            ],
            90,
            512,
        )
        if not sudo_ok:
            say("sudo failed, or asked for a password again; run this again.")
            return None
        status = re.match(rb"HTTP/1\.[01] ([0-9])[0-9]{2}", out)
        return status.group(1) if status else None

    done = {}

    class Redirect(http.server.BaseHTTPRequestHandler):
        timeout = 5

        def do_GET(self):
            asked = urlsplit(self.path)
            if self.headers.get("Host") not in (f"localhost:{port}", f"127.0.0.1:{port}", f"[::1]:{port}"):
                return self.answer(400, "Unexpected request.")
            if asked.path != spec["callback"]:
                return self.answer(404, "This is not the sign-in redirect.")
            query = parse_qs(asked.query, keep_blank_values=True)
            values = {}
            for key in PASSED:
                given = query.get(key, [])
                if len(given) > 1 or (given and not VALUE.fullmatch(given[0])):
                    return self.answer(400, "Unexpected sign-in redirect.")
                if given:
                    values[key] = given[0]
            # Only the redirect of the sign-in opened here; anything else is ignored.
            if values.get("state") not in [state + suffix for suffix in spec["state_suffixes"]] or (
                "code" not in values and "error" not in values
            ):
                return self.answer(400, "Unexpected sign-in redirect.")

            # The agent redirects after a good sign-in; its error pages are plain answers.
            done["ok"] = ask_box(f"{spec['callback']}?{urlencode(values)}") == b"3" and "error" not in values
            if done["ok"] and spec["finish"]:
                done["ok"] = ask_box(spec["finish"]) == b"2"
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

    class Listener(socketserver.TCPServer):
        # Lets a new run take the port of a recent one (Codex uses one of two fixed ports).
        # On Linux this still cannot take a port that something else listens on.
        allow_reuse_address = True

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
            say(f"Port {port} is in use on this machine; nothing was opened. Press Ctrl+C.")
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
        say("Could not open a browser here. Press Ctrl+C.")
        return 1

    deadline = time.monotonic() + REDIRECT_WAIT
    while "ok" not in done and time.monotonic() < deadline:
        ready, _, _ = select.select(listeners, [], [], 1)
        for listener in ready:
            listener.handle_request()
    for listener in listeners:
        listener.server_close()
    if "ok" not in done:
        say("No sign-in redirect came. Press Ctrl+C and run this again.")
    return 0 if done.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
