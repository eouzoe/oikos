{ lib, pkgs, envFiles, facts, homeDirectoryOverride, ... }:
let
  settingsFiles = builtins.filter (f: f.relPath == "settings.json") envFiles;
  settingsFile = if settingsFiles == [ ] then null else builtins.head settingsFiles;
  otherFiles = builtins.filter (f: f.relPath != "settings.json") envFiles;
in
{
  home.file = builtins.listToAttrs (
    map (f: {
      name = ".claude/${f.relPath}";
      value.source = f.source;
    }) otherFiles
  );

  home.packages = map (name: pkgs.${name}) (facts.agentTools or [ ]);

  home.username = facts.homeUser;
  home.homeDirectory =
    if homeDirectoryOverride != "" then
      homeDirectoryOverride
    else if pkgs.stdenv.isDarwin then
      "/Users/${facts.homeUser}"
    else
      "/home/${facts.homeUser}";
  home.stateVersion = "26.11";

  home.activation = lib.optionalAttrs (settingsFiles != [ ]) {
    copySettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      install -Dm644 ${settingsFile.source} $HOME/.claude/settings.json
    '';
  };
}
