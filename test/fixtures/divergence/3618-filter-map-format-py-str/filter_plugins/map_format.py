class FilterModule(object):
    def filters(self):
        return {'map_format': self.map_format}

    def map_format(self, value, pattern):
        if isinstance(value, dict) and isinstance(pattern, dict):
            return {k: self.map_format(v, pattern.get(k, "%s")) for k, v in value.items()}
        if isinstance(pattern, str):
            try:
                return pattern % tuple([value] * pattern.count("%s"))
            except TypeError:
                return pattern
        return pattern
