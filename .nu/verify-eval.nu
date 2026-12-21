def main [] {
  let started = (date now)
  let result = (nix-instantiate --eval --strict -E '(import ./default.nix {}).systems.agent-001.drvPath' o+e>| complete)
  let seconds = (((date now | into int) - ($started | into int)) / 1000000000)
  print $"eval drvPath exit=($result.exit_code) seconds=($seconds)"
  if $result.exit_code != 0 {
    print $result.stderr
    exit 1
  }
  if $seconds > 15 {
    print $"over budget: ($seconds)s > 15s"
    exit 1
  }
  print "V1 OK"
}
