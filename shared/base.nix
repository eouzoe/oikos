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
  nix.settings.download-buffer-size = 268435456;
  nix.settings.http-connections = 128;
  nix.settings.http3 = true;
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

  users.users.${facts.homeUser} = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [ facts.sshAuthorizedKey ];
  };
  users.users.root.openssh.authorizedKeys.keys = [ facts.sshAuthorizedKey ];
}
