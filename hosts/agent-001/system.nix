let
  sources = import ../../npins;
  oikosLib = import ../../lib.nix { inherit sources; };
in
oikosLib.evalHost (builtins.baseNameOf (toString ./.))
