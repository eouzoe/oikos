{
  agentTools = [ ];
  binaryCacheKey = "";
  binaryCacheUrl = "";
  fsType = "ext4";
  homeUser = "agent";
  hostName = "agent-001";
  rootDevice = "/dev/disk/by-id/REPLACE_ME";
  sandboxTasks = [
    (import ../../tasks/example.nix)
    (import ../../tasks/egress-demo.nix)
  ];
  sshAuthorizedKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIReplaceWithYourOwnKey00000000000000 agent@agent-001";
  systemLayer = "nixos";
}
