# Working on nclean

- **One script.** `nclean.ps1` is the tool, PowerShell 7 only, no modules. `install.ps1` must also run under Windows PowerShell 5.1. Both files stay plain ASCII.
- **The word is "purge"**, never "delete", in every text a person reads.
- **The rules stay in one place:** "Part 2: the rules" in `nclean.ps1`. A Go port will carry them over.
- **The walk decides.** `Invoke-NcWalk` is the only code that counts, lists or purges files. A purge goes through `NcNative.Purge`, which checks every object through its own handle.
- **Test on a test machine**, in a sandbox folder first, and take a baseline of user data before a real purge. Never test on a working desktop.

## Version

`MAJOR.MINOR.n`. `MAJOR.MINOR` is set by hand in `VERSION`. `n` counts the commits since `VERSION` last changed, that commit included:

```
git rev-list --count "$(git log -1 --format=%H -- VERSION)^..HEAD"
```

`$NcVersion` in `nclean.ps1` carries the full number, so every commit sets it to the count it will have.

## Git

Work on `main`. No feature branches; delete merged branches and unused worktrees. `temp/` is for scratch and is never committed.
