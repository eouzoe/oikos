def main [] {
  let started = (date now)
  let result = (devenv build outputs.systems-agent-001 o+e>| complete)
  let seconds = (((date now | into int) - ($started | into int)) / 1000000000)
  print $"build systems exit=($result.exit_code) seconds=($seconds)"
  if $result.exit_code != 0 {
    print ($result.stderr | lines | last 20 | str join "\n")
    exit 1
  }
  print "V2 OK"
}
