# `mode: preserve` on a template keeps the CONTROLLER template source's own
# permission bits (issue #3731).
#
# template.py resolves the word "preserve" on the action side:
# `'0%03o' % stat.S_IMODE(os.stat(source).st_mode)`, where source is the
# resolved controller template path. krikri forwarded the literal "preserve"
# to the template module, whose mode parser ignored it and left the dest at
# its creation mode (0666 & ~umask), so a 0600 secret template landed
# world-readable under the default umask.
