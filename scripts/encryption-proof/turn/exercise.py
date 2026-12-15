"""A disposable UDP-only coturn instance for the paired, local Swift peers."""

from pathlib import Path
import os
import secrets
import signal
import socket
import subprocess
import sys
import tempfile
import time


def stop(process):
    # Both subprocesses own a private process group, including Swift's test runner.
    if process.poll() is not None:
        return
    try:
        os.killpg(process.pid, signal.SIGTERM)
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    process.wait()


def endpoints(server):
    if server.poll() is not None:
        raise SystemExit("Local coturn exited before the media test finished.")
    listing = subprocess.run(
        ["/usr/sbin/lsof", "-nP", "-p", str(server.pid), "-a", "-i", "-Fn"],
        text=True, capture_output=True, timeout=3,
    )
    addresses = {line[1:] for line in listing.stdout.splitlines() if line.startswith("n")}
    for address in addresses:
        if not all(endpoint.startswith("127.0.0.1:") for endpoint in address.split("->")):
            raise SystemExit("The test server must have only loopback sockets.")
    return addresses


def exercise(server, work, port, password, environment):
    deadline = time.monotonic() + 10
    while endpoints(server) != {f"127.0.0.1:{port}"}:
        if time.monotonic() >= deadline:
            raise SystemExit("The loopback-only TURN listener did not become ready.")
        time.sleep(0.05)
    print("Confirmed coturn is listening only on IPv4 loopback.", flush=True)
    test = subprocess.Popen(
        ["swift", "test", "--skip-build", "--filter", "CallLoopbackTests"],
        cwd=work / "Journey", start_new_session=True,
        env={**environment, "PAEONIA_FIXTURE_PORT": str(port), "PAEONIA_FIXTURE_PASSWORD": password},
    )
    try:
        deadline = time.monotonic() + 55
        allocated = False
        while test.poll() is None:
            # The listener remains open while each endpoint allocates a relay socket.
            addresses = endpoints(server)
            allocated |= len(addresses) >= 3
            if time.monotonic() >= deadline:
                raise SystemExit("Media test timed out.")
            time.sleep(0.05)
        if test.returncode:
            raise SystemExit(test.returncode)
        if not allocated:
            raise SystemExit("Did not observe both TURN allocations.")
        print("Observed both relay allocations. Verified encrypted audio and video in both directions.")
    finally:
        stop(test)


def interrupt(_signum, _frame):
    raise KeyboardInterrupt


def main(executable, work):
    for event in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(event, interrupt)
    os.umask(0o077)
    with tempfile.TemporaryDirectory(dir=work) as name:
        directory = Path(name)
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        password = secrets.token_hex(24)
        config = directory / "coturn.conf"
        # Local synthetic traffic only. No CLI, STUN service, TLS listener, TCP server or wildcard IP.
        config.write_text(f"""listening-ip=127.0.0.1
relay-ip=127.0.0.1
listening-port={port}
relay-threads=1
no-tcp
no-tls
no-tcp-relay
no-stun
no-multicast-peers
allow-loopback-peers
allowed-peer-ip=127.0.0.1
denied-peer-ip=0.0.0.0-255.255.255.255
denied-peer-ip=::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff
realm=loopback.invalid
lt-cred-mech
user=fixture:{password}
cli-password={secrets.token_hex(24)}
pidfile={directory}/coturn.pid
log-file=stdout
""")
        environment = {"HOME": name, "TMPDIR": name, "CFFIXED_USER_HOME": name, "PATH": os.environ["PATH"]}
        server = subprocess.Popen(
            [executable, "-c", str(config)], cwd=directory, env=environment, start_new_session=True,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT,
        )
        try:
            exercise(server, work, port, password, environment)
        finally:
            stop(server)
    print("The local TURN process exited and its temporary credentials were removed.")


if __name__ == "__main__":
    try:
        main(sys.argv[1], Path(sys.argv[2]))
    except KeyboardInterrupt:
        raise SystemExit("Interrupted. Stopped the local test and server.")
