def main [] {
  let started = (date now)
  let vm = (nix-build -A vms.agent-001 --no-out-link o+e>| complete)
  if $vm.exit_code != 0 {
    print "vm build failed"
    print ($vm.stderr | lines | last 20 | str join "\n")
    exit 1
  }
  let vm_path = ($vm.stdout | str trim)
  let boot_log = "/tmp/opencode/oikos-vm-boot.log"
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
