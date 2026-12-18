# The ICU soname collision, fixed without LD_LIBRARY_PATH.
#
# Found in the NixOS mobile spike (cmux-mobile/linux/mobile-vm/nixos/
# icu-fix.nix) and still true on this nixpkgs (Swift 6.4.2): Swift
# Foundation reaches Apple's ICU (darwin.ICU, built --disable-renaming, so
# its C symbols are UNSUFFIXED: ucnv_close) through an absolute NEEDED on
# its libicucore.so, and that libicucore asks for its siblings BY SONAME —
# libicuuc.so.78, the very soname of icu4c-78 (SUFFIXED: ucnv_close_78)
# that WebKit, VTE and GTK load. One soname, two symbol-disjoint libraries:
#   cmux-adw: symbol lookup error: …ICU-76142…/libicuio.so.78:
#   undefined symbol: ucnv_close
# Fedora never sees this: one system ICU serves everyone.
#
# Fix: give Apple's ICU PRIVATE sonames (_cmux suffix; symbols untouched),
# point a private libicucore at them, and ship copies of the Foundation
# libraries whose absolute NEEDED is repointed at that libicucore. The
# set's binaries get this lib dir FIRST in their RUNPATH (cmux.nix) —
# unlike the mobile spike's LD_LIBRARY_PATH, which every shell in every
# pane would inherit.
{ lib, runCommand, patchelf, darwin, swift-corelibs-foundation, swift-foundation }:
let
  icu = darwin.ICU;
  sfx = "_cmux";
  collide = [ "libicuuc" "libicui18n" "libicuio" "libicudata" ];
  # Every Foundation library with an absolute NEEDED on Apple's libicucore.
  foundation = [
    "${swift-corelibs-foundation}/lib/libFoundation.so"
    "${swift-corelibs-foundation}/lib/libFoundationNetworking.so"
    "${swift-corelibs-foundation}/lib/libFoundationXML.so"
    "${swift-foundation}/lib/libFoundationInternationalization.so"
  ];
  repoint = lib.concatMapStringsSep " " (b: "--replace-needed ${b}.so.78 ${b}${sfx}.so.78") collide;
in
runCommand "cmux-icu-fix" { nativeBuildInputs = [ patchelf ]; } ''
  mkdir -p $out/lib

  # 1. Apple's colliding ICU libs under private sonames, wired to each other.
  for base in ${lib.concatStringsSep " " collide}; do
    cp -L ${icu}/lib/$base.so.78 $out/lib/''${base}${sfx}.so.78
    chmod u+w $out/lib/''${base}${sfx}.so.78
    patchelf --set-soname ''${base}${sfx}.so.78 $out/lib/''${base}${sfx}.so.78
  done
  for f in $out/lib/*${sfx}.so.78; do
    patchelf ${repoint} --set-rpath $out/lib $f
  done

  # 2. A private libicucore (Foundation's thin forwarder) on the private sonames.
  cp -L ${icu}/lib/libicucore.so $out/lib/libicucore.so
  chmod u+w $out/lib/libicucore.so
  patchelf ${repoint} --set-rpath "$out/lib:$(patchelf --print-rpath $out/lib/libicucore.so)" \
    $out/lib/libicucore.so

  # 3. Foundation copies whose absolute NEEDED points at the private libicucore.
  for f in ${lib.concatStringsSep " " foundation}; do
    name=$(basename $f)
    cp -L $f $out/lib/$name
    chmod u+w $out/lib/$name
    patchelf --replace-needed ${icu}/lib/libicucore.so $out/lib/libicucore.so $out/lib/$name
    # Their own deps still resolve from where they came from.
    patchelf --set-rpath "$out/lib:$(dirname $f):$(patchelf --print-rpath $f)" $out/lib/$name
  done

  # Nothing may still reach Apple's ICU by its public sonames.
  for f in $out/lib/libFoundation*.so; do
    if patchelf --print-needed $f | grep -qx "${icu}/lib/libicucore.so"; then
      echo "$f still needs Apple's public libicucore" >&2; exit 1
    fi
  done
''
