def is_glob_pattern(spec):
    return any(ch in spec for ch in "*?[")
