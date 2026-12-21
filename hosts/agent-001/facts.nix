{
  agentTools = [ ];
  binaryCacheKey = "";
  binaryCacheUrl = "";
  fsType = "ext4";
  homeUser = "agent";
  hostName = "agent-001";
  rootDevice = "/dev/disk/by-id/REPLACE_ME";
  sandboxTasks = [ (import ../../tasks/example.nix) ];
  systemLayer = "nixos";
}
