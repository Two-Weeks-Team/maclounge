import errno
import socket
import time

import uvicorn
from cottage.core import HOME, Core
from lounge.demo import demo
from lounge.runner import seed
from lounge.server import app_for


def reserve(address, *, waiting=None, timeout=100):
    """Own the loopback port before publishing a test token for this process."""
    end = time.monotonic() + timeout
    while True:
        try:
            return socket.create_server(address)
        except OSError as error:
            if error.errno != errno.EADDRINUSE or time.monotonic() >= end:
                raise
            if waiting:
                waiting()
            time.sleep(0.2)


if __name__ == "__main__":
    with reserve(("127.0.0.1", 7788)) as sock:
        c = Core(HOME / "lounge.db")
        seed(c)
        demo(c, pause=True)
        uvicorn.Server(uvicorn.Config(app_for(c))).run(sockets=[sock])
