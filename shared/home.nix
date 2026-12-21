{ lib, pkgs, envFiles, facts, homeDirectoryOverride, ... }:
let
  settingsFiles = builtins.filter (f: f.relPath == "settings.json") envFiles;
  settingsFile = builtins.head settingsFiles;
  otherFiles = builtins.filter (f: f.relPath != "settings.json") envFiles;
in
assert builtins.length settingsFiles == 1;
{
  home.file = builtins.listToAttrs (
    map (f: {
      name = ".claude/${f.relPath}";
      value.source = f.source;
    }) otherFiles
  );

  home.username = facts.homeUser;
  home.homeDirectory =
    if homeDirectoryOverride != "" then
      homeDirectoryOverride
    else
      "/home/${facts.homeUser}";
  home.stateVersion = "26.11";

  home.activation.copySettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    install -Dm644 ${settingsFile.source} $HOME/.claude/settings.json
  '';
}
