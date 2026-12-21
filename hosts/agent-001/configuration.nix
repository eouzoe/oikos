{ lib, sources, ... }:
let
  facts = import ./facts.nix;
in
{
  imports = [
    ../../shared/base.nix
  ]
  ++ lib.optional (facts.sandboxTasks != [ ]) ../../shared/sandbox.nix;

  fileSystems."/" = {
    device = facts.rootDevice;
    fsType = facts.fsType;
  };

  networking.hostName = facts.hostName;
}
