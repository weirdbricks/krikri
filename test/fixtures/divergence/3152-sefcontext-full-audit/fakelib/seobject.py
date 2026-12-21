import json
import os

SEMANAGE_FCONTEXT_ALL = "all files"
SEMANAGE_FCONTEXT_BLOCK = "block device"
SEMANAGE_FCONTEXT_CHAR = "character device"
SEMANAGE_FCONTEXT_DIR = "directory"
SEMANAGE_FCONTEXT_REG = "regular file"
SEMANAGE_FCONTEXT_LINK = "symbolic link"
SEMANAGE_FCONTEXT_PIPE = "named pipe"
SEMANAGE_FCONTEXT_SOCK = "socket"
file_types = {}

LETTER_TO_STR = {
    "a": "all files", "b": "block device", "c": "character device",
    "d": "directory", "f": "regular file", "l": "symbolic link",
    "p": "named pipe", "s": "socket",
}

def _db_path():
    return os.environ.get("FAKE_SEMANAGE_DB", "semstate.json")

def _load():
    try:
        with open(_db_path()) as handle:
            data = json.load(handle)
    except Exception:
        data = {}
    data.setdefault("fcontexts", [])
    data.setdefault("equivalences", {})
    return data

def _save(data):
    with open(_db_path(), "w") as handle:
        json.dump(data, handle)

class fcontextRecords:
    def __init__(self, sestore=""):
        if os.environ.get("FAKE_SEMANAGE_ERROR"):
            raise RuntimeError(os.environ["FAKE_SEMANAGE_ERROR"])
        self.sestore = sestore
        data = _load()
        self.fcontexts = [dict(rec) for rec in data["fcontexts"]]
        self.equiv = dict(data["equivalences"])
        self.equiv_dist = {}
        self.reload = True

    def set_reload(self, do_reload):
        self.reload = do_reload

    def get_all(self):
        records = {}
        for rec in self.fcontexts:
            ftype_str = LETTER_TO_STR.get(rec["ftype"], rec["ftype"])
            context = rec.get("context", "")
            if context == "<<None>>":
                value = None
            else:
                parts = context.split(":", 3)
                while len(parts) < 4:
                    parts.append(None)
                value = tuple(parts)
            records[(rec["target"], ftype_str)] = value
        return records

    def _write_records(self):
        data = _load()
        data["fcontexts"] = self.fcontexts
        data["equivalences"] = self.equiv
        _save(data)

    def add(self, target, setype, ftype, serange, seuser):
        if os.environ.get("FAKE_SEMANAGE_ERROR"):
            raise RuntimeError(os.environ["FAKE_SEMANAGE_ERROR"])
        context = "%s:object_r:%s:%s" % (seuser, setype, serange)
        self.fcontexts = [r for r in self.fcontexts if not (r["target"] == target and r["ftype"] == ftype)]
        self.fcontexts.append({"target": target, "ftype": ftype, "context": context})
        self._write_records()

    def modify(self, target, setype, ftype, serange, seuser):
        if os.environ.get("FAKE_SEMANAGE_ERROR"):
            raise RuntimeError(os.environ["FAKE_SEMANAGE_ERROR"])
        context = "%s:object_r:%s:%s" % (seuser, setype, serange)
        found = False
        for rec in self.fcontexts:
            if rec["target"] == target and rec["ftype"] == ftype:
                rec["context"] = context
                found = True
        if not found:
            self.fcontexts.append({"target": target, "ftype": ftype, "context": context})
        self._write_records()

    def delete(self, target, ftype):
        if os.environ.get("FAKE_SEMANAGE_ERROR"):
            raise RuntimeError(os.environ["FAKE_SEMANAGE_ERROR"])
        if ftype in LETTER_TO_STR or ftype in LETTER_TO_STR.values():
            letter = ftype
            for key, value in LETTER_TO_STR.items():
                if value == ftype:
                    letter = key
            before = len(self.fcontexts)
            self.fcontexts = [r for r in self.fcontexts if not (r["target"] == target and r["ftype"] == letter)]
            if len(self.fcontexts) == before:
                raise RuntimeError("fcontext %s %s not found" % (target, ftype))
        elif self.equiv.get(target) == ftype:
            del self.equiv[target]
        else:
            raise RuntimeError("unknown fcontext type %s" % ftype)
        self._write_records()

    def add_equal(self, target, substitute):
        if os.environ.get("FAKE_SEMANAGE_ERROR"):
            raise RuntimeError(os.environ["FAKE_SEMANAGE_ERROR"])
        self.equiv[target] = substitute
        self._write_records()

    def modify_equal(self, target, substitute):
        if os.environ.get("FAKE_SEMANAGE_ERROR"):
            raise RuntimeError(os.environ["FAKE_SEMANAGE_ERROR"])
        self.equiv[target] = substitute
        self._write_records()
