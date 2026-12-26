# Terminal

Command palette: **Open terminal**.

## What runs
`cat`, `grep`, `head`, `ls`, `tail`, `wc`, started directly from the system
with the arguments you typed, in the project folder. There is no shell: no
pipes, redirects, variables or wildcards. Input (stdin) is not supported.

## Git
No Git executable is bundled (JGit is a library), so there is no Git CLI.
Use the app's Git screens. No native binaries or ABI packaging are added.

## Boundaries
Paths must be relative and stay inside the project, including through
symlinks. This is an argument check, not an OS sandbox. The environment is
empty, history is not saved, and common tokens are masked in output. Output
keeps the newest 100,000 characters. Stop kills the process.

## Manual device check
Open a project, run `ls`, `cat <file>`, `cat /etc/hosts` (refused),
`tail -f <file>` then Stop, and `git status` (explained).
