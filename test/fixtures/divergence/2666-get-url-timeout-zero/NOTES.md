# #2666 - get_url request-failure shapes (see NOTES in playbook.yml header)

---
# Issue #2666 shape D: timeout: 0 makes urllib's socket non-blocking,
# so the connect dies with EINPROGRESS - "<urlopen error [Errno 115]
# Operation now in progress>". The first task's port need not listen
# (the non-blocking connect never completes either way); the second
# task pins ftplib's outright refusal of timeout=0, whose result is
# fetch_url's ValueError branch ({msg, url, status: -1}).
- name: probe
