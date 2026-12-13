# #2579 - ansible.builtin.user: empty home path on create

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What diverged.** `create_user_useradd` pre-creates a home whose parent
directory is missing (`since useradd cannot create it`), so `home: ""`
fails in `create_homedir('')` with `[Errno 2] No such file or directory:
''` before useradd runs. krikri skipped the pre-creation and reported the account created.

No useradd is reached, so no stub is needed.
