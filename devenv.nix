{ pkgs, ... }:
{
  packages = with pkgs; [
    nushell
    jq
  ];

  processes.verify-eval = {
    exec = "nu .nu/verify-eval.nu";
    start.enable = false;
  };

  processes.verify-fetch = {
    exec = "nu .nu/verify-fetch.nu";
    start.enable = false;
  };

  processes.verify-boot = {
    exec = "nu .nu/verify-boot.nu";
    start.enable = false;
  };

  processes.verify-task = {
    exec = "nu .nu/verify-task.nu";
    start.enable = false;
  };
}
