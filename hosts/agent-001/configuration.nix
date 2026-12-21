{ ... }:
{
  imports = [ ../../shared/base.nix ];

  fileSystems."/" = {
    device = "/dev/disk/by-id/REPLACE_ME";
    fsType = "ext4";
  };

  networking.hostName = "agent-001";
}
