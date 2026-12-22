import gzip
import io
import sys
import tarfile


def make_tar_gz(files):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tf:
        for name, data in files:
            ti = tarfile.TarInfo(name)
            ti.size = len(data)
            ti.mtime = 0
            ti.uid = 0
            ti.gid = 0
            ti.uname = "root"
            ti.gname = "root"
            ti.mode = 0o644
            tf.addfile(ti, io.BytesIO(data))
    out = io.BytesIO()
    with gzip.GzipFile(fileobj=out, mode="wb", mtime=0, filename="") as gz:
        gz.write(buf.getvalue())
    return out.getvalue()


def ar_member(name, data):
    hdr = (
        f"{name:<16}"
        f"{0:<12}"
        f"{0:<6}"
        f"{0:<6}"
        f"{100644:<8}"
        f"{len(data):<10}"
        "`\n"
    ).encode("ascii")
    out = hdr + data
    if len(data) % 2 == 1:
        out += b"\n"
    return out


def build(desc_len):
    control = (
        "Package: krikri-spec-deb\n"
        "Version: 1.0\n"
        "Architecture: all\n"
        "Maintainer: spec <spec@local>\n"
        "Description: " + ("X" * desc_len) + "\n"
    ).encode()
    control_gz = make_tar_gz([("./control", control)])
    data_gz = make_tar_gz([("./usr/share/doc/krikri-spec-deb/NOTE", b"odd ar padding\n")])
    archive = b"!<arch>\n"
    archive += ar_member("debian-binary", b"2.0\n")
    archive += ar_member("control.tar.gz", control_gz)
    archive += ar_member("data.tar.gz", data_gz)
    return archive, len(control_gz)


if __name__ == "__main__":
    out_path = sys.argv[1]
    for desc_len in range(1, 200):
        archive, control_size = build(desc_len)
        if control_size % 2 == 1:
            with open(out_path, "wb") as f:
                f.write(archive)
            break
    else:
        raise SystemExit("could not make an odd-sized control member")
