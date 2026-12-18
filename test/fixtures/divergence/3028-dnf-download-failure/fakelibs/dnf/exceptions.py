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
    # dnf/exceptions.py's real shape: the errmap renders one
    # "<key>: <error>" line per failing package, "\n"-joined.
    def __init__(self, errmap):
        self.errmap = errmap

    @staticmethod
    def errmap2str(errmap):
        errstrings = []
        for key in errmap:
            for error in errmap[key]:
                msg = '%s: %s' % (key, error) if key else '%s' % error
                errstrings.append(msg)
        return '\n'.join(errstrings)

    def __str__(self):
        return self.errmap2str(self.errmap)
