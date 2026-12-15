from ..core import Core as Base


class Core(Base):
    def __init__(self, path):
        super().__init__(path, "ref")
