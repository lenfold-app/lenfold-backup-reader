# Vendored: Argon2 reference implementation

- **Source:** https://github.com/P-H-C/phc-winner-argon2 (the Password Hashing Competition winner; RFC 9106 authors' reference code)
- **Commit:** f57e61e19229e23c4445b85494dbf7c07de721cb (2021-06-25), the latest commit on the repository
- **Licence:** CC0 1.0 or Apache 2.0, at our choice (see LICENSE). We use it under **Apache 2.0**.
- **Files:** only the portable reference implementation: `argon2.c`, `core.c`, `encoding.c`, `ref.c`, `thread.c`, the BLAKE2b sources and `include/argon2.h`. The SSE `opt.c` is not included. Built with `ARGON2_NO_THREADS`, since Glassline uses one lane.
- **Changes:** none. The files are byte-for-byte as downloaded (`SHA256SUMS`).
- **Verified by:** `PLVaultTests/Argon2Tests` checks the official Argon2id known-answer vectors from the upstream `src/test.c`.
- **Reviewed:** scanned for network, file, process and system calls on 2026-11-29; none present. Only license URLs in comments.
- **Why vendored and not a package:** Glassline's rule is no remote package dependencies (`scripts/audit-network.sh`).
