{ lib, pkgs, sources, memMib, vcpu, ... }:
{
  imports = [ "${sources.microvm}/nixos-modules/microvm" ];

  microvm.hypervisor = "firecracker";
  microvm.kernelParams = [ "lockdown=integrity" ];
  microvm.mem = memMib;
  microvm.vcpu = vcpu;
  microvm.vsock.cid = 101;

  networking.hostName = "task";

  nixpkgs.config.allowUnfreePredicate =
    pkg: builtins.elem (lib.getName pkg) [ "claude-code" ];

  system.stateVersion = "26.11";

  users.users.task = {
    isNormalUser = true;
    packages = with pkgs; [
      claude-code
      git
      jq
      ripgrep
    ];
  };
}
