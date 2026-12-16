"""An exclusive lock on a file, the same on every system the host runs on."""

import sys

if sys.platform == "win32":
    import msvcrt

    def lock(f, wait=True):
        """Takes the file's exclusive lock, or raises BlockingIOError when another process holds it and wait is
        False."""
        f.seek(0)
        try:
            msvcrt.locking(f.fileno(), msvcrt.LK_LOCK if wait else msvcrt.LK_NBLCK, 1)
        except OSError as exc:
            raise BlockingIOError(str(exc)) from exc

else:
    import fcntl

    def lock(f, wait=True):
        """Takes the file's exclusive lock, or raises BlockingIOError when another process holds it and wait is
        False."""
        fcntl.flock(f, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
