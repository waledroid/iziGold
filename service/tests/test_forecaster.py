import pytest

from app.config import Settings
from app.forecaster import FakeForecaster, RulesForecaster, get_forecaster


def test_fake_shape_and_order():
    fc = FakeForecaster().forecast([1.0 * i for i in range(100)], horizon=16)
    assert len(fc.q50) == 16
    assert all(a <= b <= c for a, b, c in zip(fc.q10, fc.q50, fc.q90))


def test_fake_follows_trend():
    closes = [3000.0 + 2.0 * i for i in range(100)]
    fc = FakeForecaster().forecast(closes, 16)
    assert fc.q50[-1] > closes[-1]


def test_rules_forecaster_is_neutral():
    closes = [3000.0 + 2.0 * i for i in range(50)]
    fc = RulesForecaster().forecast(closes, 16)
    assert fc.q10 == [closes[-1]] * 16
    assert fc.q50 == [closes[-1]] * 16
    assert fc.q90 == [closes[-1]] * 16


def test_factory_defaults_to_rules(monkeypatch):
    monkeypatch.delenv("FORECASTER", raising=False)
    s = Settings(_env_file=None)
    assert isinstance(get_forecaster(s), RulesForecaster)


def test_factory_fake():
    s = Settings(_env_file=None, forecaster="fake")
    assert isinstance(get_forecaster(s), FakeForecaster)


def test_factory_timemoe_not_implemented():
    s = Settings(_env_file=None, forecaster="timemoe")
    with pytest.raises(NotImplementedError):
        get_forecaster(s)
