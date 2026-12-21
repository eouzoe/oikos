{ lib, pkgs, sources, envFiles, memMib, taskName, vcpu, ... }:
let
  topFiles = builtins.filter (f: !(lib.hasInfix "/" f.relPath)) envFiles;
  topDirs =
    lib.unique (
      map (
        f:
        let
          parts = lib.splitString "/" f.relPath;
        in
        if builtins.length parts > 1 then builtins.head parts else ""
      ) envFiles
    );
  linkRules =
    map (
      f: "L /home/task/.claude/${f.relPath} - - - - /etc/oikos/claude/${f.relPath}"
    ) topFiles
    ++ map (
      d: "L /home/task/.claude/${d} - - - - /etc/oikos/claude/${d}"
    ) (builtins.filter (d: d != "") topDirs);
in
{

  environment.etc = builtins.listToAttrs (
    map (f: {
      name = "oikos/claude/${f.relPath}";
      value.source = f.source;
    }) envFiles
  );

  microvm.hypervisor = "cloud-hypervisor";
  microvm.mem = memMib;
  microvm.shares = [
    {
      source = "/nix/store";
      mountPoint = "/nix/.ro-store";
      proto = "virtiofs";
      tag = "ro-store";
    }
    {
      source = "/var/lib/oikos/tasks/${taskName}/workspace";
      mountPoint = "/workspace";
      proto = "virtiofs";
      tag = "workspace";
    }
  ];
  microvm.storeOnDisk = false;
  microvm.vcpu = vcpu;

  networking.hostName = "task";

  system.stateVersion = "26.11";

  systemd.services.oikos-task = {
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" ];
    serviceConfig.Type = "oneshot";
    script = ''
      set -eu
      if [ -f /workspace/.oikos-command ]; then
        set +e
        PATH="/etc/profiles/per-user/task/bin:/run/current-system/sw:$PATH" ${pkgs.util-linux}/bin/runuser -u task -- ${pkgs.coreutils}/bin/timeout 150 /bin/sh -c "$(cat /workspace/.oikos-command)" > /workspace/.oikos-output.log 2>&1
        echo $? > /workspace/.oikos-status
        set -e
      fi
      systemctl poweroff
    '';
  };
  systemd.tmpfiles.rules = [
    "d /home/task/.claude 0755 task users -"
  ]
  ++ linkRules
  ++ [
    "L /home/task/.claude/.credentials.json - - - - /workspace/creds/claude-credentials.json"
  ];

  users.users.task.isNormalUser = true;
}
