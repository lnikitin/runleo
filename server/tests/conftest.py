import pytest
from service import Service, StandIn


@pytest.fixture
def make(tmp_path):
    """Starts servers with the settings that a test needs."""
    all: list[Service] = []

    def make(**settings: str) -> Service:
        folder = tmp_path / str(len(all))
        folder.mkdir()
        all.append(Service(folder, **settings))
        return all[-1].start()

    yield make
    for s in all:
        s.stop(hard=True)


@pytest.fixture
def client(make):
    return make()


@pytest.fixture
def stand_in():
    s = StandIn()
    yield s
    s.server.shutdown()
