{ lib, pkgs, facts, ... }:
{
  boot.loader.efi.canTouchEfiVariables = true;

  documentation.enable = false;

  programs.command-not-found.enable = false;
  boot.loader.systemd-boot.enable = true;

  networking.firewall.enable = true;
  networking.useNetworkd = true;

  nix.channel.enable = false;
  nix.settings.auto-optimise-store = true;
  nix.settings.experimental-features = [ "nix-command" ];
  nix.settings.http-connections = 128;
  nix.settings.max-substitution-jobs = 128;
  nix.settings.substituters =
    lib.optionals (facts.binaryCacheUrl != "") [
      "${facts.binaryCacheUrl}?priority=1"
    ];
  nix.settings.trusted-public-keys =
    lib.optionals (facts.binaryCacheKey != "") [
      facts.binaryCacheKey
    ];

  security.lockKernelModules = true;
  security.tpm2.enable = true;

  services.openssh.enable = true;
  services.openssh.settings = {
    KbdInteractiveAuthentication = false;
    PasswordAuthentication = false;
    PermitRootLogin = "prohibit-password";
  };

  system.stateVersion = "26.11";

  time.timeZone = "Asia/Taipei";

  users.users.ops = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIReplaceWithYourOwnKey00000000000000 ops@agent-001"
    ];
  };
  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIReplaceWithYourOwnKey00000000000000 ops@agent-001"
  ];
}
