"""引擎 SSE 流正常结束时的重连退避测试。

历史 bug：async for 正常结束（服务器优雅关闭 SSE）时 while 立即重连，
形成无间隔 CPU/网络风暴；只有异常分支有 5s 退避。
"""

import unittest
from unittest import mock

from src.application.trading_engine import TradingEngine


class _EndingStream:
    """每次 stream() 立即正常结束，记录被调用次数。"""

    def __init__(self):
        self.calls = 0

    async def stream(self):
        self.calls += 1
        if False:  # pragma: no cover - 仅用于让本方法成为 async generator
            yield


class ReconnectBackoffTest(unittest.IsolatedAsyncioTestCase):
    async def test_normal_stream_end_backs_off_before_reconnect(self):
        stream = _EndingStream()
        engine = TradingEngine.__new__(TradingEngine)
        engine._running = True
        engine.stream_client = stream
        engine._server_connected = False
        engine.config = mock.Mock(server_url="http://test")
        engine._publish_status = mock.Mock()
        engine._log = mock.Mock()

        sleep_calls = []

        async def fake_sleep(seconds):
            sleep_calls.append(seconds)
            # 第二次 sleep 后停止引擎，让循环收敛
            if len(sleep_calls) >= 2:
                engine._running = False

        with mock.patch("src.application.trading_engine.asyncio.sleep", side_effect=fake_sleep):
            await engine._run_loop()

        self.assertGreaterEqual(stream.calls, 2)
        self.assertIn(5, sleep_calls)


if __name__ == "__main__":
    unittest.main()
