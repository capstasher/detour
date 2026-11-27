"""Local test exits for the e2e run, all on one asyncio loop in a background thread:

- SOCKS5 proxies that log every target and relay it directly, or (when switched "dead")
  accept the handshake but refuse every CONNECT, like wireproxy with a broken tunnel.
- An HTTP CONNECT proxy that wants a Basic username/password.
"""

import asyncio
import base64
import socket
import threading


class ProxyLog:
    def __init__(self):
        self._entries = []
        self._lock = threading.Lock()

    def add(self, kind, target):
        with self._lock:
            self._entries.append((kind, target))

    def entries(self, kind=None):
        with self._lock:
            return [e for e in self._entries if kind is None or e[0] == kind]

    def targets(self, kind=None):
        return [t for _, t in self.entries(kind)]

    def clear(self):
        with self._lock:
            self._entries.clear()


class Switch:
    """Flip .dead to make a proxy act like wireproxy with a broken tunnel: every open
    connection drops and new CONNECTs are refused."""

    def __init__(self, dead=False):
        self._dead = dead
        self.hang = False  # dead + hang: never answer CONNECT, like a tunnel that silently stopped
        self.open = set()

    @property
    def dead(self):
        return self._dead

    @dead.setter
    def dead(self, value):
        self._dead = value
        if value:
            for w in list(self.open):
                try:
                    w.transport.abort()
                except Exception:
                    pass
            self.open.clear()


async def _pipe(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except Exception:
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass


async def _socks5(reader, writer, log, name, switch):
    try:
        _, n = await reader.readexactly(2)
        await reader.readexactly(n)
        writer.write(b"\x05\x00")
        await writer.drain()
        _, cmd, _, atyp = await reader.readexactly(4)
        if atyp == 1:
            host = socket.inet_ntoa(await reader.readexactly(4))
        elif atyp == 3:
            host = (await reader.readexactly((await reader.readexactly(1))[0])).decode()
        else:
            host = socket.inet_ntop(socket.AF_INET6, await reader.readexactly(16))
        port = int.from_bytes(await reader.readexactly(2), "big")
        log.add(name, f"{host}:{port}")
        if switch.dead and switch.hang:
            switch.open.add(writer)
            await reader.read()  # until the browser gives up
            writer.close()
            return
        up = None
        if not switch.dead:
            try:
                up = await asyncio.wait_for(asyncio.open_connection(host, port), 10)
            except Exception:
                up = None
        if up is None:
            writer.write(b"\x05\x04\x00\x01" + bytes(6))  # host unreachable
            await writer.drain()
            writer.close()
            return
        writer.write(b"\x05\x00\x00\x01" + bytes(6))
        await writer.drain()
        switch.open.update((writer, up[1]))
        await asyncio.gather(_pipe(reader, up[1]), _pipe(up[0], writer))
        switch.open.discard(writer)
        switch.open.discard(up[1])
    except Exception:
        writer.close()


async def _http_connect(reader, writer, log, creds):
    try:
        head = (await reader.readuntil(b"\r\n\r\n")).decode("latin1").split("\r\n")
        method, target, _ = head[0].split(" ", 2)
        headers = {k.lower(): v for k, v in (line.split(": ", 1) for line in head[1:] if ": " in line)}
        if headers.get("proxy-authorization") != "Basic " + base64.b64encode(creds.encode()).decode():
            log.add("http-407", target)
            writer.write(b'HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="detour-test"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
            await writer.drain()
            writer.close()
            return
        log.add(f"http-{method.lower()}", target)
        host, port = target.rsplit(":", 1)
        up_r, up_w = await asyncio.wait_for(asyncio.open_connection(host, int(port)), 10)
        writer.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        await writer.drain()
        await asyncio.gather(_pipe(reader, up_w), _pipe(up_r, writer))
    except Exception:
        writer.close()


class Servers:
    def __init__(self):
        self.log = ProxyLog()
        self.loop = asyncio.new_event_loop()
        threading.Thread(target=self._run, daemon=True).start()

    def _run(self):
        asyncio.set_event_loop(self.loop)
        self.loop.run_forever()

    def _start(self, factory, port):
        async def go():
            await asyncio.start_server(factory, "127.0.0.1", port)

        asyncio.run_coroutine_threadsafe(go(), self.loop).result(10)

    def socks(self, port, name, switch=None):
        switch = switch or Switch()
        self._start(lambda r, w: _socks5(r, w, self.log, name, switch), port)
        return switch

    def http_auth(self, port, creds):
        self._start(lambda r, w: _http_connect(r, w, self.log, creds), port)
