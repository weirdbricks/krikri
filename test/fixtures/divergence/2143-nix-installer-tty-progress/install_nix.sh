#!/bin/sh
# The tty-sensitive half of nix 2.36.0's binary-tarball `install` script
# (single-user path), which is what the task actually runs: the real
# installer is downloaded by the role and unpacks its own `install`, so this
# case ships the excerpt instead of fetching 27 MB and writing /nix.
#
# The `[ -t 0 ]` guards are the real script's own lines: the progress loop
# prints one dot per store path only when stdin is a terminal, and the
# newline after the prefix is only inserted when it is not. Under real's
# `ssh -tt` the module's child inherits the ssh session's pty, so fd 0 is a
# terminal and every store path gets a dot (issue #2143).
echo "performing a single-user installation of Nix..." >&2

if [ "$(id -u)" -eq 0 ]; then
    printf '\e[1;31mwarning: installing Nix as root is not supported by this script!\e[0m\n'
fi

printf "copying Nix to %s..." "/nix/store" >&2
# Insert a newline if no progress is shown.
if [ ! -t 0 ]; then
  echo ""
fi

# The real loop walks the tarball's 63 nix/store entries; the names carry no
# meaning here, only the count of dots the tty branch emits.
for i in $(seq 1 63); do
    if [ -t 0 ]; then
      printf "." >&2
    fi
done
echo "" >&2

# nix-env's failure is what stops the installer on a host where the nixbld
# group does not exist; the wording below is that tool's own.
echo "warning: the group 'nixbld' specified in 'build-users-group' does not exist" >&2
echo "installing 'nix-2.36.0'" >&2
echo "error: the group 'nixbld' specified in 'build-users-group' does not exist" >&2
echo "$0: unable to install Nix into your default profile" >&2
exit 1
