{ config, lib, pkgs, sources, envFiles, ... }:
let
  genericMemMib = 2048;
  genericVcpu = 2;
  maxOutputBytes = 10485760;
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

  assertions = [
    {
      assertion = config.microvm.interfaces == [ ];
      message = "microvm.interfaces == []";
    }
    {
      assertion = !config.networking.wireless.enable;
      message = "networking.wireless.enable == false";
    }
  ];

  microvm.hypervisor = "firecracker";
  microvm.interfaces = [ ];
  microvm.mem = genericMemMib;
  microvm.storeDiskType = "erofs";
  microvm.storeOnDisk = true;
  microvm.shares = [ ];
  microvm.volumes = [
    {
      image = "input.img";
      mountPoint = "/workspace";
      readOnly = true;
      autoCreate = false;
      size = 256;
      fsType = "ext4";
    }
    {
      image = "output.img";
      mountPoint = "/oikos-out";
      readOnly = false;
      autoCreate = true;
      size = 64;
      fsType = "ext4";
    }
  ];
  microvm.vcpu = genericVcpu;

  documentation.enable = false;

  networking.hostName = "task";
  networking.wireless.enable = false;

  programs.command-not-found.enable = false;

  system.stateVersion = "26.11";

  systemd.services.oikos-task = {
    wantedBy = [ "multi-user.target" ];
    after = [
      "local-fs.target"
      "workspace.mount"
      "oikos-out.mount"
    ];
    wants = [
      "workspace.mount"
      "oikos-out.mount"
    ];
    serviceConfig.Type = "oneshot";
    script = ''
      set -eu
      spec=/workspace/runtime-spec.json
      jq=${pkgs.jq}/bin/jq
      fail_spec() {
        echo "oikos-task: runtime spec invalid: $1" >&2
        rm -f /oikos-out/.oikos-status /oikos-out/.oikos-output.log
        printf '%s\n' "oikos-task: runtime spec invalid: $1" > /oikos-out/.oikos-output.log
        printf '65' > /oikos-out/.oikos-status
        ${pkgs.coreutils}/bin/sync
        printf 'OIKOS_TASK_DONE rc=65\n' > /dev/console || true
        exit 65
      }
      [ -f "$spec" ] || fail_spec "missing /workspace/runtime-spec.json"
      "$jq" -e 'type == "object"' "$spec" > /dev/null 2>&1 || fail_spec "runtime-spec.json is not a JSON object"
      for field in task_id run_id timeout_seconds vcpu mem_mib command workspace account; do
        "$jq" -e --arg f "$field" 'has($f)' "$spec" > /dev/null 2>&1 || fail_spec "missing field $field"
      done
      check_string() {
        "$jq" -e --arg f "$1" 'getpath([$f]) | (type == "string" and length > 0)' "$spec" > /dev/null 2>&1 || fail_spec "$1 must be a non-empty string"
      }
      check_positive_int() {
        "$jq" -e --arg f "$1" 'getpath([$f]) | (type == "number" and . >= 1 and . == floor)' "$spec" > /dev/null 2>&1 || fail_spec "$1 must be a positive integer"
      }
      check_string task_id
      check_string run_id
      check_string command
      check_string account
      check_positive_int timeout_seconds
      check_positive_int vcpu
      check_positive_int mem_mib
      [ "$("$jq" -r '.workspace' "$spec")" = "/workspace" ] || fail_spec "workspace must be /workspace"
      timeout_seconds=$("$jq" -r '.timeout_seconds' "$spec")
      task_command=$("$jq" -r '.command' "$spec")
      rm -f /oikos-out/.oikos-status /oikos-out/.oikos-output.log
      tmp_out="$(${pkgs.coreutils}/bin/mktemp)"
      set +e
      PATH="/run/current-system/sw:$PATH" ${pkgs.util-linux}/bin/runuser -u task -- ${pkgs.coreutils}/bin/timeout "$timeout_seconds" /bin/sh -c "$task_command" > "$tmp_out" 2>&1
      rc=$?
      set -e
      ${pkgs.coreutils}/bin/head -c ${toString maxOutputBytes} "$tmp_out" > /oikos-out/.oikos-output.log
      printf '%s' "$rc" > /oikos-out/.oikos-status
      ${pkgs.coreutils}/bin/sync
      rm -f "$tmp_out"
      printf 'OIKOS_TASK_DONE rc=%s\n' "$rc" > /dev/console || true
    '';
  };
  systemd.tmpfiles.rules = [
    "d /home/task/.claude 0755 task users -"
  ]
  ++ linkRules
  ++ [
    "L /home/task/.claude/.credentials.json - - - - /workspace/creds/claude-credentials.json"
  ];

  users.users.task = {
    isNormalUser = true;
    uid = 1000;
  };
}
