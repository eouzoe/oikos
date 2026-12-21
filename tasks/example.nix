{
  account = "default";
  command = "ls -la /workspace; ls -la ~/.claude; ls -la ~/.claude/skills/example; cat /workspace/hello.txt; test -f ~/.claude/.credentials.json && echo CREDS_PRESENT || echo CREDS_ABSENT; cat ~/.claude/skills/example/SKILL.md | head -3";
  memMib = 2048;
  name = "example";
  timeoutSeconds = 180;
  vcpu = 2;
  workspace = ./example-workspace;
}
