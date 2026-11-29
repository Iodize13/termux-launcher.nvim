# Alternative: encrypted git remote for the org notes

This was an alternative way to sync `~/org`. teamtype syncs it now. See "Join the org sync" in `CLAUDE.md`.

## Goal

Keep the notes in a git remote on the server in Finland, encrypted so the server cannot read
them.

## git-remote-gcrypt

Of the tools considered, this one fits the goal best.

- It stores the repository encrypted on the remote. The remote can be an rsync or sftp
  server, or an ordinary git server.
- Files in the local checkout stay plain. GPG encrypts them only on `git push`, so git's
  3-way merge works as usual. The server sees only encrypted data.

Two things to watch for:

- A long-standing bug makes every `git push` behave as if it had `--force`. If one machine
  pushes without pulling first, it can drop commits that another machine pushed. Run
  `git config gcrypt.require-explicit-force-push true`, and push through a script that always pulls
  first.
- It sometimes repacks without warning. The push then uploads the whole history again and
  takes far longer than usual. A vault of text stays small enough for this not to matter, but
  a vault with many images gets slow.

## git-crypt

git-crypt encrypts only chosen files. It leaves file names, commit messages, and other
metadata in the clear. For notes the file names alone reveal a lot, so this doc does
not recommend it.

## The phone

The phone is the biggest problem. GitJournal on Android does not support gcrypt, so Android needs
Termux with git and gpg. iOS has no workable option.

## Decision

Not used. In the user's experience, ready-to-eat software always works better than gluing
each piece together by hand, which ends up hacky. This setup would glue git,
git-remote-gcrypt, GPG, and a pull-before-push script together on every machine, and still
need a workaround for the force-push bug. teamtype does the sync as one tool, so it replaced this setup.
