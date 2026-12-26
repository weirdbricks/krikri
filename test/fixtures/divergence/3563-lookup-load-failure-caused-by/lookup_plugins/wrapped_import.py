# Fails to load the way community.hashi_vault does without hvac: an error of
# the plugin's own, raised while handling the ImportError.
try:
    import krikri_no_such_library
except ImportError:
    raise ImportError("wrapped_import needs krikri_no_such_library")
