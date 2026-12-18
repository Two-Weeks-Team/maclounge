"""Tracing is off in every run the product starts. Neither the environment (LANGSMITH_TRACING,
LANGCHAIN_TRACING_V2, LANGSMITH_TRACING_V2) nor a caller that turned tracing on around it can turn it on for a graph,
an agent or a model call inside. No tracer client is created, so nothing is queued to send."""

import functools
from contextlib import contextmanager


@contextmanager
def trace_off():
    from langsmith.run_helpers import tracing_context

    with tracing_context(enabled=False):
        yield


def untraced(fn):
    @functools.wraps(fn)
    def wrapper(*args, **kwargs):
        with trace_off():
            return fn(*args, **kwargs)

    return wrapper
