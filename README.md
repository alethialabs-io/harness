# harness — the private half of the Alethia agent harness

Private. Company operations for the agent fleet that works on
[`alethialabs-io/alethialabs`](https://github.com/alethialabs-io/alethialabs): the spend, deletion,
merge, worktree and runtime guards, the session hooks, the board protocol, the programme ledger,
the credential broker and the maintainer-only skills.

The public repo keeps what a contributor with a fork can use. This repo holds what needs company
access, or names company infrastructure, spend or people. The split and its reasons are design
#7975.

## Layout

It is cloned **beside** the app checkout, at `../harness` relative to it. The public shim
`scripts/harness.sh` (#8088) looks for it there, and so does `install.sh`.

```
~/work/Alethia-Labs/
  app/       # alethialabs-io/alethialabs (main checkout, pinned to dev)
  harness/   # this repo
```

## Status

Bootstrap (R0/R1 of #7975). The in-tree copies in the public repo stay authoritative until
`install.sh` has been run and probed on the maintainer's machine (R2). Until then, nothing here is
loaded by any session.
