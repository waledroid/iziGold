from abc import ABC, abstractmethod
from dataclasses import dataclass

import numpy as np


@dataclass
class QuantileForecast:
    q10: list[float]
    q50: list[float]
    q90: list[float]


class Forecaster(ABC):
    @abstractmethod
    def forecast(self, closes: list[float], horizon: int) -> QuantileForecast: ...


class FakeForecaster(Forecaster):
    """Deterministic linear extrapolation — for tests and lightweight trending checks."""

    def forecast(self, closes, horizon):
        x = np.arange(len(closes))
        slope, intercept = np.polyfit(x, np.array(closes), 1)
        q50 = [float(intercept + slope * (len(closes) + i)) for i in range(1, horizon + 1)]
        band = float(np.std(np.diff(closes))) or 1e-9
        return QuantileForecast(q10=[v - band for v in q50], q50=q50, q90=[v + band for v in q50])


class RulesForecaster(Forecaster):
    """Deterministic, dependency-free fast tier (default on VPS).

    Deliberately NEUTRAL: answers within <1 ms so the synchronous /analyze path
    never blocks the EA, grades nothing, and blocks nothing.
    """

    def forecast(self, closes, horizon):
        last = float(closes[-1])
        return QuantileForecast(q10=[last] * horizon, q50=[last] * horizon,
                                q90=[last] * horizon)


def get_forecaster(settings) -> Forecaster:
    f_name = (getattr(settings, "forecaster", None) or "rules").lower()
    if f_name == "fake":
        return FakeForecaster()
    if f_name in ("rules", "none"):
        return RulesForecaster()
    if f_name == "timemoe":
        raise NotImplementedError("ML forecasters are disabled on the minimal VPS branch")
    raise ValueError(f"unsupported forecaster on VPS branch: {settings.forecaster} (use 'rules' or 'fake')")
