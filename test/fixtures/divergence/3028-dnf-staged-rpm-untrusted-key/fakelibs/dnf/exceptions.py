class Error(Exception):
    pass


class MarkingError(Error):
    pass


class DepsolveError(Error):
    pass


class PackagesNotInstalledError(Error):
    pass


class CompsError(Error):
    pass


class MarkingErrors(Error):
    pass


class DownloadError(Error):
    pass
