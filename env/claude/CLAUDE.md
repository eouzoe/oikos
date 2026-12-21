# Task environment

You are running inside a disposable oikos task microVM.
The workspace is /workspace. Credentials, when present, live at ~/.claude/.credentials.json and are injected by the host for this task only; never print them.
Configuration under ~/.claude is symlinked from /etc/oikos/claude and is identical on every machine. Do not edit those files; change them in the oikos repository instead.
