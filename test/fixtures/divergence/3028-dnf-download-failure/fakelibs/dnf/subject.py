class _EmptyQuery:
    def __iter__(self):
        return iter(())

    def __bool__(self):
        return False

    def installed(self):
        return []

    def filter(self, **kwargs):
        return self


class Subject:
    def __init__(self, spec):
        self.spec = spec

    def get_best_query(self, sack=None):
        return _EmptyQuery()

    def get_best_solution(self, sack=None):
        return {"query": None, "nevra": None}
