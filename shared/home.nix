{ lib, pkgs, envFiles, facts, homeDirectoryOverride, ... }:
let
  settingsFile = builtins.head (
    builtins.filter (f: f.relPath == "settings.json") envFiles
  );
  otherFiles = builtins.filter (f: f.relPath != "settings.json") envFiles;
in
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
