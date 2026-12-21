def main [] {
  if not ("/run/current-system" | path exists) {
    print "FAIL: not a NixOS host; declarative task verification cannot pass here"
    exit 1
  }
  let started = (date now)
  let run = (^oikos-run-task-example o+e>| complete)
  let seconds = ((date now) - $started | into duration | get seconds)
  print $"task exit=($run.exit_code) seconds=($seconds)"
  if $run.exit_code != 0 {
    exit 1
  }
  let record = (open /var/lib/oikos/tasks/example/record.json)
  if $record.status != 0 {
    print $"record status=($record.status)"
    exit 1
  }
  let output_hash = (^sha256sum /var/lib/oikos/tasks/example/output.log | split words | get 0)
  if $output_hash != $record.outputHash {
    print "output hash mismatch"
    exit 1
  }
  print "V4+V5 OK"
}
