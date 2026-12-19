# CloudCodeIPATool

The private iOS IPA workflow builds `ipatool` from the immutable upstream
commit `3e84853e2e5d60540a5022b64895d496910144eb` and applies the adjacent
stdin-only credential patch before running the upstream iOS build script.
Both private TrollStore workflows call `scripts/build_cloudcode_ipatool.sh`;
the public iOS build does not embed or expose this executable.

The patch is intentionally limited to the Cloud Code process boundary:

- The Cloud Code app sends Apple ID, password, and optional 2FA code only through stdin.
- The embedded `login` command does not register `--email`, `--password`, or `--auth-code` credential flags. This patch does not assert how upstream dependencies handle inherited environment variables.
- The verbose login event does not record the Apple ID.
- The binary carries a protocol marker checked by the iOS app before execution.

The public iOS workflow does not embed this tool. Only the private TrollStore
workflows build and embed it.
