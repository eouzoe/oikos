def main [] {
  let started = (date now)
  let vm = (devenv build outputs.vms-agent-001 o+e>| complete)
  if $vm.exit_code != 0 {
    print "vm build failed"
    print ($vm.stderr | lines | last 20 | str join "\n")
    exit 1
  }
  let vm_path = ($vm.stdout | from json | get "outputs.vms-agent-001")
  let boot = (^timeout 45 $"($vm_path)/bin/run-agent-001-vm" o+e>| complete)
  let seconds = (((date now | into int) - ($started | into int)) / 1000000000)
  print $"boot exit=($boot.exit_code) seconds=($seconds)"
  let reached_login = (do -i { $boot.stdout | str contains "login:" } | default false)
  if not $reached_login {
    print "login prompt not reached"
    exit 1
  }
  print "V3 OK"
}
