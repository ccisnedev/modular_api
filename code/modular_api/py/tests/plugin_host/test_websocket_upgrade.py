"""Parity guard for the Dart WebSocket fix.

An upgrade must never be answered by the error pipeline, and request logs must never carry the query
string (tokens travel there). Every ASGI middleware here passes a non-``http`` scope straight
through, so a ``websocket`` connection never sees the error, logging, metrics or tracing code.
"""

from __future__ import annotations

from typing import Any

import pytest
from starlette.testclient import TestClient
from starlette.types import ASGIApp, Receive, Scope, Send
from starlette.websockets import WebSocket

from modular_api import ModularApi


class WebSocketEcho:
    """A user-mounted middleware serving ``/ws``, the way a WebSocket route sits next to ModularApi."""

    def __init__(self, app: ASGIApp) -> None:
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] == "websocket" and scope["path"] == "/ws":
            socket = WebSocket(scope, receive, send)
            await socket.accept()
            await socket.send_text("echo:" + await socket.receive_text())
            await socket.close()
            return
        await self.app(scope, receive, send)


def make_api() -> ModularApi:
    api = ModularApi(base_path="/api", title="Ws", version="1.0.0")
    api.use(WebSocketEcho)
    return api


def test_websocket_connection_is_not_answered_by_the_error_pipeline(
    capsys: pytest.CaptureFixture[str],
) -> None:
    with TestClient(make_api().build()) as client:
        with client.websocket_connect("/ws?token=secret-token") as socket:
            socket.send_text("hi")
            assert socket.receive_text() == "echo:hi"

    captured = capsys.readouterr()
    output = captured.out + captured.err
    assert "Unhandled error" not in output
    assert "secret-token" not in output


def test_request_logs_carry_the_path_only_never_the_query_string(
    capsys: pytest.CaptureFixture[str],
) -> None:
    with TestClient(make_api().build()) as client:
        client.get("/api/nothing?token=secret-token")

    output: Any = capsys.readouterr().out
    assert "request completed" in output
    assert "secret-token" not in output
