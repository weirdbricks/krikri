# #3937 - community.crypto writes fail like write_file on unwritable dirs

- Issue: https://github.com/weirdbricks/krikri/issues/3937
- Module: `community.crypto.openssl_privatekey` (issue repro, Ed25519 into a
  0555 directory)
- Real: `write_file()` stages in the system tempdir, then `atomic_move`'s
  sibling-stage mkstemp fails on the unwritable directory and raises
  `The destination directory '<dir>' is not writable by the current user.`,
  which write_file wraps as `Error while writing result: ...`.
- krikri before the fix staged next to the destination and leaked a raw
  Crystal `Error opening file with mode 'w': ... Permission denied` instead.
- The same write_file helper now serves openssl_privatekey, openssl_csr,
  openssl_dhparam, openssl_pkcs12, openssl_publickey and x509_certificate.
