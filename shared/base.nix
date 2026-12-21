{ pkgs, ... }:
{
  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.enable = true;

  environment.systemPackages = with pkgs; [
    firecracker
    jq
  ];

  networking.firewall.enable = true;
  networking.useNetworkd = true;

  nix.channel.enable = false;
  nix.settings.auto-optimise-store = true;
  nix.settings.experimental-features = [ "nix-command" ];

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

  users.groups.kvm.members = [ "ops" ];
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
