import socket
import threading

from canvas_host import reserve


def test_competing_host_waits_until_release():
    with socket.socket() as first:
        first.bind(("127.0.0.1", 0))
        address = first.getsockname()
        first.listen()
        retried = threading.Event()

        def release():
            assert retried.wait(timeout=3)
            first.close()

        thread = threading.Thread(target=release)
        thread.start()
        try:
            with reserve(address, waiting=retried.set) as second:
                assert second.getsockname() == address
                assert retried.is_set()
        finally:
            thread.join()
