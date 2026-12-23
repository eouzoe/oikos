{ pkgs }:
pkgs.rustPlatform.buildRustPackage {
  pname = "oikos-bundle";
  version = "0.1.0";
  src = ../crates/oikos-bundle;
  cargoLock.lockFile = ../crates/oikos-bundle/Cargo.lock;
  nativeBuildInputs = [ pkgs.pkg-config ];
  buildInputs = [ pkgs.zstd ];
  doCheck = false;
}
