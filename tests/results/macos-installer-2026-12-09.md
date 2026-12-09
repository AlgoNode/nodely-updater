# macOS one-line installer run, 2026-12-09

Host: Scaleway Apple Silicon M2-M, macOS 26.7.3 (25G342), arm64, user `m1`, system Bash 3.2.
A private `goal network` (one online validator wallet) ran on the Mac; the delegation registry
(1001), reti stub (1003) and gate (1005) were deployed to it from the network's owner account.

`install-macos.sh --app-id 1005 --creator ISK7P2…VLEVQ --mirror https://fixture.invalid --yes`
completed: signature verified for B13C…1E63, NodeUp 0.5.3 downloaded and verified, scripts
installed under `/opt/nodely-updater`, telemetry enabled anonymously, the delegate wallet was
created with its words and QR, the owner funded the 3,281,300 µA escrow with an empty note, the
grant settled, `delegate.mnemonic` holds 25 words, and the launchd job `org.nodely.updater` is
loaded and exited 0.

Two installer defects were found by this run and fixed in the same session:

- The release guard piped `updater.sh help` into `grep -q` under `set -o pipefail`; macOS Bash 3.2
  writes the usage heredoc line by line, so `grep -q` exiting at the match killed the writer with
  SIGPIPE and the pipeline failed although the match was found. The guard now captures the output
  and matches it, and the Linux installer got the same change.
- System LibreSSL has no `sha512-256`, which the delegation proofs need. The installer now checks
  for it, uses Homebrew's `openssl@3` (installing it when missing) and puts that directory first
  in the job PATH, so both the enrollment and the scheduled job see a capable openssl.
