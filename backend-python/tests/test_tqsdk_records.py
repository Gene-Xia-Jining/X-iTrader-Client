"""tqsdk_records 的行转换：nan 转 None、时间转北京时间、持仓按方向拆行。

不连接天勤：用假对象替换 tqsdk 的 Entity，只验证纯转换逻辑。
"""

import unittest

from src.infrastructure.trading.tqsdk_records import (
    _account_snapshot,
    _number,
    _order_rows,
    _position_rows,
    _time_text,
    _trade_rows,
)


class FakeEntity:
    def __init__(self, **kwargs):
        self.__dict__.update(kwargs)

    def __getitem__(self, key):
        return self.__dict__[key]


class NumberTest(unittest.TestCase):
    def test_nan_and_inf_become_none(self):
        # tqsdk 未就绪字段是 nan，JSON 不允许，必须转 None
        self.assertIsNone(_number(float("nan")))
        self.assertIsNone(_number(float("inf")))
        self.assertIsNone(_number(None))
        self.assertEqual(_number(1.5), 1.5)
        self.assertEqual(_number(0), 0.0)


class TimeTextTest(unittest.TestCase):
    def test_nanoseconds_to_beijing_time(self):
        # 2024-01-01 00:00:00 UTC = 北京时间 08:00:00.000
        self.assertEqual(_time_text(1704067200 * 10**9), "2024-01-01 08:00:00.000")
        # 带毫秒的纳秒
        self.assertEqual(_time_text(1704067200 * 10**9 + 123 * 10**6), "2024-01-01 08:00:00.123")

    def test_missing_time(self):
        self.assertIsNone(_time_text(0))
        self.assertIsNone(_time_text(None))


class PositionRowsTest(unittest.TestCase):
    def test_split_long_and_short_directions(self):
        positions = {
            "SHFE.rb2405": FakeEntity(
                exchange_id="SHFE",
                instrument_id="rb2405",
                pos_long=2,
                pos_short=3,
                open_price_long=3800.0,
                open_price_short=float("nan"),
                position_price_long=3790.0,
                position_price_short=3810.0,
                float_profit_long=120.0,
                float_profit_short=float("nan"),
                margin_long=7600.0,
                margin_short=11400.0,
            )
        }
        trades = {
            "t1": FakeEntity(
                trade_id="t1", order_id="o1", exchange_id="SHFE", instrument_id="rb2405",
                direction="BUY", offset="OPEN", price=3800.0, volume=2,
                trade_date_time=0, commission=10.0,
            )
        }
        rows = _position_rows(positions, trades=trades)
        self.assertEqual([r["direction"] for r in rows], ["多", "空"])
        self.assertEqual(rows[0]["symbol"], "SHFE.rb2405")
        self.assertEqual(rows[0]["volume"], 2)
        # rb 乘数 10，2 手多头，开仓 3800，浮动盈亏 120 -> 当前价 = 3800 + 120/(2*10) = 3806.0
        self.assertEqual(rows[0]["last_price"], 3806.0)
        self.assertEqual(rows[0]["commission"], 10.0)
        self.assertIsNone(rows[1]["open_price"])
        self.assertIsNone(rows[1]["commission"])
        self.assertEqual(rows[1]["margin"], 11400.0)

    def test_zero_volume_direction_skipped(self):
        positions = {
            "DCE.m2405": FakeEntity(
                exchange_id="DCE",
                instrument_id="m2405",
                pos_long=1,
                pos_short=0,
                open_price_long=3000.0,
                open_price_short=float("nan"),
                position_price_long=3000.0,
                position_price_short=float("nan"),
                float_profit_long=0.0,
                float_profit_short=float("nan"),
                margin_long=3000.0,
                margin_short=0.0,
            )
        }
        self.assertEqual(len(_position_rows(positions)), 1)
        self.assertEqual(_position_rows(positions)[0]["direction"], "多")


class OrderRowsTest(unittest.TestCase):
    def test_nan_volumes_fall_back_to_zero(self):
        """tqsdk 手数字段初始值是 nan，不能直接 int() 否则抛 ValueError。"""
        orders = {
            "o1": FakeEntity(
                order_id="o1", exchange_id="SHFE", instrument_id="rb2405",
                direction="BUY", offset="OPEN",
                volume_orign=float("nan"), volume_left=float("nan"),
                limit_price=float("nan"), trade_price=float("nan"),
                status="", last_msg="", insert_date_time=0,
            )
        }
        row = _order_rows(orders)[0]
        self.assertEqual(row["volume_orign"], 0)
        self.assertEqual(row["volume_left"], 0)

    def test_newest_first_and_text_mapping(self):
        orders = {
            "o1": FakeEntity(
                order_id="o1",
                exchange_id="SHFE",
                instrument_id="rb2405",
                direction="BUY",
                offset="OPEN",
                volume_orign=1,
                volume_left=0,
                limit_price=float("nan"),
                trade_price=3800.0,
                status="FINISHED",
                last_msg="全部成交",
                insert_date_time=1704067200 * 10**9,
            ),
            "o2": FakeEntity(
                order_id="o2",
                exchange_id="SHFE",
                instrument_id="rb2405",
                direction="SELL",
                offset="CLOSETODAY",
                volume_orign=1,
                volume_left=1,
                limit_price=3900.0,
                trade_price=float("nan"),
                status="ALIVE",
                last_msg="已报",
                insert_date_time=(1704067200 + 60) * 10**9,
            ),
        }
        rows = _order_rows(orders)
        self.assertEqual([r["order_id"] for r in rows], ["o2", "o1"])
        self.assertEqual(rows[1]["direction_text"], "买")
        self.assertEqual(rows[1]["offset_text"], "开仓")
        self.assertEqual(rows[0]["offset_text"], "平今")
        self.assertEqual(rows[0]["status_text"], "已报")
        self.assertIsNone(rows[1]["limit_price"])


class TradeRowsTest(unittest.TestCase):
    @staticmethod
    def _sa_trade(tid, direction, offset, price, t_s):
        return FakeEntity(
            trade_id=tid,
            order_id="o-" + tid,
            exchange_id="CZCE",
            instrument_id="SA701",
            direction=direction,
            offset=offset,
            price=price,
            volume=1,
            trade_date_time=t_s * 10**9,
        )

    def test_trade_rows(self):
        trades = {
            "t1": FakeEntity(
                trade_id="t1",
                order_id="o1",
                exchange_id="SHFE",
                instrument_id="rb2405",
                direction="BUY",
                offset="OPEN",
                price=3800.0,
                volume=1,
                trade_date_time=(1704067200 + 30) * 10**9,
            )
        }
        rows = _trade_rows(trades)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["offset_text"], "开仓")
        self.assertEqual(rows[0]["trade_time"], "2024-01-01 08:00:30.000")

    def test_cross_day_close_matches_history_open(self):
        """平昨仓须用历史开仓成本配对，不能误用反手后新仓的成本。

        复现 454f5fd3 案例：10-21 开多 944，10-29 平昨仓卖 973 后反手开空，
        当日 11:05 又反手开多 982。旧逻辑 fallback 拿到"当前多头 982"的
        开仓价，把本应 +580 的盈利算成 -180。
        """
        history = [
            {
                "symbol": "CZCE.SA701",
                "direction": "BUY",
                "offset": "OPEN",
                "price": 944.0,
                "volume": 1,
                "trade_time": "2026-10-21 22:00:00.985",
            }
        ]
        trades = {
            "t1": self._sa_trade("t1", "SELL", "CLOSE", 973.0, 100),
            "t2": self._sa_trade("t2", "SELL", "OPEN", 973.0, 101),
            "t3": self._sa_trade("t3", "BUY", "CLOSE", 982.0, 200),
            "t4": self._sa_trade("t4", "BUY", "OPEN", 982.0, 201),
        }
        rows = _trade_rows(trades, history_trades=history)
        by_id = {r["trade_id"]: r for r in rows}
        # 平昨仓 944 多头：(973 - 944) * 1 * 20 = +580
        self.assertEqual(by_id["t1"]["realized_profit"], 580.0)
        # 当日开空 973 平 982：(973 - 982) * 20 = -180
        self.assertEqual(by_id["t3"]["realized_profit"], -180.0)

    def test_cross_day_reversal_without_remaining_position(self):
        """昨仓平掉后反手开空、当前已无多头持仓时，历史回放仍能算出盈亏。

        复现 a5b8f5a9 案例：10-29 开多 982，10-30 平昨仓卖 961 后反手开空，
        旧逻辑取不到 open_price_long 导致盈亏永远为空。
        """
        history = [
            {
                "symbol": "CZCE.SA701",
                "direction": "BUY",
                "offset": "OPEN",
                "price": 982.0,
                "volume": 1,
                "trade_time": "2026-10-29 11:05:14.058",
            }
        ]
        trades = {
            "t1": self._sa_trade("t1", "SELL", "CLOSE", 961.0, 300),
            "t2": self._sa_trade("t2", "SELL", "OPEN", 961.0, 301),
        }
        rows = _trade_rows(trades, history_trades=history)
        by_id = {r["trade_id"]: r for r in rows}
        # (961 - 982) * 1 * 20 = -420
        self.assertEqual(by_id["t1"]["realized_profit"], -420.0)

    def test_history_close_consumes_history_pool(self):
        """历史平仓要先消耗历史池，只把未平部分留给当日配对。"""
        history = [
            {
                "symbol": "CZCE.SA701",
                "direction": "BUY",
                "offset": "OPEN",
                "price": 950.0,
                "volume": 2,
                "trade_time": "2026-10-20 10:00:00.000",
            },
            {
                "symbol": "CZCE.SA701",
                "direction": "SELL",
                "offset": "CLOSE",
                "price": 955.0,
                "volume": 1,
                "trade_time": "2026-10-20 11:00:00.000",
            },
        ]
        trades = {"t1": self._sa_trade("t1", "SELL", "CLOSE", 960.0, 400)}
        rows = _trade_rows(trades, history_trades=history)
        # 池中剩 1 手 950 的昨仓：(960 - 950) * 1 * 20 = +200
        self.assertEqual(rows[0]["realized_profit"], 200.0)

    def test_close_without_history_is_none(self):
        """历史缺失时保持 None：宁可显示为空，也不能拿错误成本硬算。"""
        trades = {"t1": self._sa_trade("t1", "SELL", "CLOSE", 973.0, 100)}
        rows = _trade_rows(trades, history_trades=None)
        self.assertIsNone(rows[0]["realized_profit"])


class AccountSnapshotTest(unittest.TestCase):
    def test_nan_fields_become_none(self):
        acc = FakeEntity(
            balance=100000.0,
            available=float("nan"),
            margin=10000.0,
            float_profit=0.0,
            position_profit=0.0,
            close_profit=float("nan"),
            commission=5.0,
            risk_ratio=0.1,
            pre_balance=100000.0,
            static_balance=100000.0,
        )
        snapshot = _account_snapshot(acc)
        self.assertEqual(snapshot["balance"], 100000.0)
        self.assertIsNone(snapshot["available"])
        self.assertIsNone(snapshot["close_profit"])


if __name__ == "__main__":
    unittest.main()
