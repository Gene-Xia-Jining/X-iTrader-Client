import sys
from dataclasses import dataclass
from datetime import datetime
from enum import Enum
from typing import Any, Optional


class LogLevel(str, Enum):
    INFO = "INFO"
    WARNING = "WARNING"
    ERROR = "ERROR"
    SUCCESS = "SUCCESS"


@dataclass
class LogEvent:
    message: str
    level: LogLevel = LogLevel.INFO
    timestamp: datetime = None

    def __post_init__(self):
        if self.timestamp is None:
            self.timestamp = datetime.now()


@dataclass
class StatusChangedEvent:
    trading_active: bool
    server_connected: bool
    account_id: str = ""


@dataclass
class TradingStartedEvent:
    account_id: str = ""


@dataclass
class TradingStoppedEvent:
    account_id: str = ""


@dataclass
class SignalReceivedEvent:
    signal: Any


@dataclass
class TradeExecutedEvent:
    symbol: str
    target_position: int
    order_id: Optional[str] = None


@dataclass
class TradeFailedEvent:
    symbol: str
    error: str
    # 失败信号在 K 线上的定位（信号 exec_time / exec_price 原样透传）：
    # 壳端据此在图上画失败标记并支持点击重试。逐 tick 策略无这两个字段，
    # 壳端按 received_at 近似定位。
    signal_id: str = ""
    target_position: Optional[int] = None
    side: Optional[str] = None
    exec_time: Optional[int] = None
    exec_price: Optional[float] = None
    received_at: Optional[int] = None


@dataclass
class ConfigChangedEvent:
    pass


class EventBus:
    def __init__(self):
        self._handlers: dict[type, list] = {}

    def subscribe(self, event_type: type, handler):
        if event_type not in self._handlers:
            self._handlers[event_type] = []
        self._handlers[event_type].append(handler)

    def unsubscribe(self, event_type: type, handler):
        if event_type in self._handlers and handler in self._handlers[event_type]:
            self._handlers[event_type].remove(handler)

    def publish(self, event):
        event_type = type(event)
        if event_type in self._handlers:
            for handler in self._handlers[event_type]:
                try:
                    handler(event)
                except Exception as e:
                    import traceback
                    print(f"Error publishing {event}: {e}", file=sys.stderr)
                    traceback.print_exc()

    async def publish_async(self, event):
        event_type = type(event)
        if event_type in self._handlers:
            for handler in self._handlers[event_type]:
                try:
                    result = handler(event)
                    if hasattr(result, "__await__"):
                        await result
                except Exception as e:
                    import traceback
                    print(f"Error publishing async {event}: {e}", file=sys.stderr)
                    traceback.print_exc()
