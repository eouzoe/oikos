{ pkgs }:
pkgs.writers.writePython3Bin "oikos-host-proxy" { flakeIgnore = [ "E501" ]; } ./oikos-host-proxy.py
