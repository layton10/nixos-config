{ pkgs ? import <nixpkgs> {} }:
let
  python = pkgs.python3.withPackages (ps: [ ps.pygobject3 ]);
  themeWatcher = pkgs.stdenvNoCC.mkDerivation {
    name = "quicklauncher-gtk-watch";
    dontUnpack = true;
    nativeBuildInputs = [ pkgs.gobject-introspection pkgs.wrapGAppsHook3 ];
    buildInputs = [ pkgs.gtk3 pkgs.gsettings-desktop-schemas python ];
    installPhase = ''
      mkdir -p "$out/bin"
      echo '#!${python}/bin/python3' > "$out/bin/quicklauncher-gtk-watch"
      cat ${./theme.py} >> "$out/bin/quicklauncher-gtk-watch"
      chmod +x "$out/bin/quicklauncher-gtk-watch"
    '';
  };
  config = pkgs.runCommand "quicklauncher-config" {} ''
    mkdir -p $out
    cp ${./shell.qml} $out/shell.qml
    cp ${./MenuView.qml} $out/MenuView.qml
    cp ${./Pill.qml} $out/Pill.qml
    cp ${./backend.py} $out/backend.py
    cp ${./gear.svg} $out/gear.svg
    cp ${./power.svg} $out/power.svg
    substituteInPlace "$out/shell.qml" \
      --replace-fail '["python3", Quickshell.shellPath("theme.py")]' '["${themeWatcher}/bin/quicklauncher-gtk-watch"]' \
      --replace-fail '"python3"' '"${python}/bin/python3"'
  '';
  utilities = with pkgs; [
    glib networkmanager (pkgs.network-manager-applet or pkgs.networkmanagerapplet) bluez blueman
    pulseaudio pavucontrol nwg-look systemd foot
  ];
in pkgs.writeShellScriptBin "quicklauncher" ''
  export PATH="$PATH:${pkgs.lib.makeBinPath utilities}"
  export XDG_DATA_DIRS="''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/${pkgs.gsettings-desktop-schemas.name}"
  qs=${pkgs.quickshell}/bin/qs
  config=${config}/shell.qml
  # Serialize the check and launch. Never pass this lock into the daemon.
  exec 9>"$XDG_RUNTIME_DIR/quicklauncher-start.lock" || exit 1
  ${pkgs.util-linux}/bin/flock -w 10 9 || exit 1
  unset QUICKLAUNCHER_PRELOAD
  case "$1" in
    --stop) exec "$qs" -p "$config" ipc call quicklauncher stop 9>&- ;;
    --preload) method=ping; export QUICKLAUNCHER_PRELOAD=1 ;;
    --show) method=openLauncher ;;
    ""|--toggle) method=toggle ;;
    *) echo "Usage: quicklauncher [--preload|--show|--toggle|--stop]" >&2; exit 2 ;;
  esac
  if "$qs" -p "$config" ipc call quicklauncher "$method" 9>&- >/dev/null 2>&1; then
    exit 0
  fi
  "$qs" -p "$config" -n -d 9>&- || exit $?
  # Keep the startup lock until the IPC target can accept the next request.
  for ((attempt=0; attempt<60; attempt++)); do
    if "$qs" -p "$config" ipc call quicklauncher ping 9>&- >/dev/null 2>&1; then
      exit 0
    fi
    ${pkgs.coreutils}/bin/sleep 0.05
  done
  echo "Quicklauncher did not become ready." >&2
  exit 1
''
