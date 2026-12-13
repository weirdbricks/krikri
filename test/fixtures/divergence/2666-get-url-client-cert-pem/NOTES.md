# #2666 - get_url request-failure shapes (see NOTES in playbook.yml header)

---
# Issue #2666 shape B: fetch_url builds the SSL context (loading
# client_cert) before urllib parses the URL, so a non-PEM cert fails
# even a plain http:// fetch. The URL is a closed loopback port: the
# failure must be the PEM error, never a connection error, so the case
# is offline and needs no server. junk.pem ships with the case.
- name: probe
  hosts: localhost
