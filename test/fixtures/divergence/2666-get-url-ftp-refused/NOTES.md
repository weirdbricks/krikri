# #2666 - get_url request-failure shapes (see NOTES in playbook.yml header)

---
# Issue #2666 shape C: an ftp:// connect to a closed port is a plain
# URLError in urllib ("<urlopen error [Errno 111] Connection refused>"),
# not an ftplib wrapping - FTPHandler wraps the exception as
# URLError(exp) and urllib prints str(exp). Port 18473 is left closed,
# so the case is offline and deterministic.
- name: probe
  hosts: localhost
