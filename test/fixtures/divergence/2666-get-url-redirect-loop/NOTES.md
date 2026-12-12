# #2666 - get_url request-failure shapes (see NOTES in playbook.yml header)

---
# Issue #2666 shape A: a redirect loop raises HTTPError in urllib, so
# get_url reports msg "Request failed" with status_code/response set -
# krikri used to report a bare URLError text with no status_code. The
# loop server is the case's own (loop_server.py) on loopback, started by
# the play and killed at its end; the port is fixed, as in the other
# get_url corpus cases, and appears verbatim in both engines' output.
- name: probe
