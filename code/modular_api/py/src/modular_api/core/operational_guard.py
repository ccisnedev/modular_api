"""The guard of a protected operational endpoint and the request it receives (issue #90, ADR-0007).

Mirror of ``operational_guard`` in TypeScript and Dart.
"""

from __future__ import annotations

import inspect
from collections.abc import Awaitable, Callable, Iterable
from dataclasses import dataclass
from typing import Literal

from starlette.requests import Request

GuardDecision = Literal["allow", "unauthenticated", "forbidden", "not_found"]
_DECISIONS: tuple[str, ...] = ("allow", "unauthenticated", "forbidden", "not_found")


@dataclass(frozen=True)
class GuardResult:
    """The guard's decision. Build it with the classmethods.

    - ``allow()``: serve the endpoint.
    - ``unauthenticated(challenge)``: 401 with ``WWW-Authenticate: <challenge>``. Without a
      ``challenge`` the ``operational_challenge`` option is used; with neither the answer is 500,
      never a bare 401.
    - ``forbidden()``: 403, for callers that are identified but not allowed, or for protections that
      are not based on credentials (an IP allowlist).
    - ``not_found()``: the same 404 as a path that does not exist, hiding the endpoint.
    """

    result: GuardDecision
    challenge: str | None = None

    @classmethod
    def allow(cls) -> GuardResult:
        return cls("allow")

    @classmethod
    def unauthenticated(cls, challenge: str | None = None) -> GuardResult:
        return cls("unauthenticated", challenge)

    @classmethod
    def forbidden(cls) -> GuardResult:
        return cls("forbidden")

    @classmethod
    def not_found(cls) -> GuardResult:
        return cls("not_found")


class OperationalHeaders:
    """Request headers, case-insensitive, with every value of a repeated header. Read-only."""

    __slots__ = ("_values",)

    def __init__(self, pairs: Iterable[tuple[str, str]] = ()) -> None:
        values: dict[str, list[str]] = {}
        for name, value in pairs:
            values.setdefault(name.lower(), []).append(value)
        self._values = values

    def get(self, name: str) -> str | None:
        """The first value of the header, or ``None``. A value is never split on commas."""
        found = self._values.get(name.lower())
        return found[0] if found else None

    def get_all(self, name: str) -> list[str]:
        """Every value of the header in the order received; empty when absent. Always a copy."""
        return list(self._values.get(name.lower(), ()))


@dataclass(frozen=True)
class OperationalRequest:
    """What a guard sees of the request. Identical in the three SDKs and independent of the HTTP library.

    There is no query string and no body: credentials travel in headers.
    """

    #: Uppercase, e.g. ``GET`` (``HEAD`` requests reach GET endpoints).
    method: str
    #: Path only, without the query string, as received.
    path: str
    headers: OperationalHeaders
    #: The address of the direct TCP peer, or ``None`` when the server does not know it. Never taken
    #: from ``X-Forwarded-For`` or ``Forwarded``: behind a proxy it is the proxy's address. Run the
    #: ASGI server with ``proxy_headers=False`` (``serve()`` does) so the server does not rewrite it.
    remote_address: str | None


OperationalGuard = Callable[[OperationalRequest], GuardResult | Awaitable[GuardResult]]
"""Decides who reaches a protected operational endpoint, sync or async. A guard that raises, or
returns anything that is not a ``GuardResult``, makes the request fail with 500 and serves no content."""


def operational_request_from(request: Request) -> OperationalRequest:
    """Builds the guard's view of a Starlette request."""
    scope = request.scope
    raw_path = scope.get("raw_path")
    path = raw_path.decode("latin-1") if isinstance(raw_path, bytes) else str(scope["path"])
    query_at = path.find("?")
    if query_at != -1:
        path = path[:query_at]
    client = scope.get("client")
    # Never X-Forwarded-For or Forwarded: only the address the server reports for the socket.
    remote = str(client[0]) if client else None
    return OperationalRequest(
        method=request.method.upper(),
        path=path,
        headers=OperationalHeaders(
            (name.decode("latin-1"), value.decode("latin-1")) for name, value in request.headers.raw
        ),
        remote_address=remote,
    )


async def evaluate_guard(guard: OperationalGuard, request: OperationalRequest) -> GuardResult:
    """Runs the guard and checks what it returned; anything unexpected raises, so the request fails closed."""
    result: object = guard(request)
    if inspect.isawaitable(result):
        result = await result
    if (
        type(result) is GuardResult
        and result.result in _DECISIONS
        and (result.challenge is None or (type(result.challenge) is str and result.result == "unauthenticated"))
    ):
        return result
    raise TypeError(f"[modular_api] An operational guard returned an invalid GuardResult: {_describe(result)}")


def _describe(value: object) -> str:
    try:
        return repr(value)
    except Exception:  # noqa: BLE001 - a broken __repr__ must not hide the real error
        return type(value).__name__
