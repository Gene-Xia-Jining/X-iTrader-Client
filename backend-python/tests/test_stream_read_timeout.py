"""SSE 读超时测试：服务器重启后的半开连接必须能被检测并重连。

历史 bug：stream() 用 httpx(timeout=None) 逐行读 SSE，服务器重启 / 隧道中断
留下的半开连接既不返回行也不抛异常，引擎的 5 秒重连循环永远不触发，界面却
显示「已连接」。读超时把半开连接变成 TimeoutError，交给引擎重连。
"""

import asyncio
import unittest
from unittest import mock

import httpx

from src.infrastructure.api.client import ServerStreamClient


class _FakeResponse:
    """模拟一个建立成功、但随后再无任何字节的 SSE 响应（半开连接）。"""

    def raise_for_status(self):
        return None

    def aiter_lines(self):
        async def gen():
            # 永不产出、永不结束——正是服务器重启后半开连接的形态
            await asyncio.Event().wait()
            yield  # pragma: no cover

        return gen()


class _FakeStreamCM:
    def __init__(self, response):
        self._response = response

    async def __aenter__(self):
        return self._response

    async def __aexit__(self, *args):
        return False


class _FakeClient:
    def __init__(self, response):
        self._response = response

    async def __aenter__(self):
        return self

    async def __aexit__(self, *args):
        return False

    def stream(self, method, url, headers):
        return _FakeStreamCM(self._response)


class StreamReadTimeoutTest(unittest.IsolatedAsyncioTestCase):
    async def test_stalled_stream_raises_timeout(self):
        client = ServerStreamClient(server_url="http://test", symbols=["SA"])
        # 把超时调小，测试不必真的等 45 秒
        with mock.patch.object(ServerStreamClient, "SSE_READ_TIMEOUT", 0.05), \
             mock.patch(
                 "src.infrastructure.api.client.httpx.AsyncClient",
                 return_value=_FakeClient(_FakeResponse()),
             ):
            with self.assertRaises(TimeoutError):
                async for _ in client.stream():
                    pass

    async def test_normal_lines_are_still_parsed(self):
        """超时机制不能破坏正常 SSE 帧的解析。"""
        signal_payload = (
            '{"id":"1","symbol":"SA","side":"long","price":100.0,'
            '"target_position":1,"updated_at":1,"strategy_id":"supertrend"}'
        )

        class OkResponse(_FakeResponse):
            def aiter_lines(self):
                async def gen():
                    yield "event: trading_result"
                    yield f"data: {signal_payload}"
                    yield ""

                return gen()

        client = ServerStreamClient(server_url="http://test", symbols=["SA"])
        with mock.patch(
            "src.infrastructure.api.client.httpx.AsyncClient",
            return_value=_FakeClient(OkResponse()),
        ):
            got = [s async for s in client.stream()]

        self.assertEqual(len(got), 1)
        self.assertEqual(got[0].symbol, "SA")
        self.assertEqual(got[0].target_position, 1)


if __name__ == "__main__":
    unittest.main()
