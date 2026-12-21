{ pkgs }:
let
  python = pkgs.python3.withPackages (ps: [ ps.pygobject3 ]);
  tools = with pkgs; [
    grim slurp wf-recorder ffmpeg-full wl-clipboard libnotify pulseaudio
  ];
  themeWatcher = pkgs.stdenvNoCC.mkDerivation {
    name = "quickcapture-gtk-watch";
    dontUnpack = true;
    nativeBuildInputs = [ pkgs.gobject-introspection pkgs.wrapGAppsHook3 ];
    buildInputs = [ pkgs.gtk3 pkgs.gsettings-desktop-schemas python ];
    installPhase = ''
      mkdir -p "$out/bin"
      echo '#!${python}/bin/python3' > "$out/bin/quickcapture-gtk-watch"
      cat ${../launcher/theme.py} >> "$out/bin/quickcapture-gtk-watch"
      chmod +x "$out/bin/quickcapture-gtk-watch"
    '';
  };
  config = pkgs.runCommand "quickcapture-config" {} ''
    mkdir -p "$out"
    cp ${./capture.py} "$out/capture.py"
    cp ${./Toolbar.qml} "$out/Toolbar.qml"
    cp ${./shell.qml} "$out/shell.qml"
    substituteInPlace "$out/shell.qml" \
      --replace-fail '@python@' '${pkgs.python3}/bin/python3' \
      --replace-fail '@watcher@' '${themeWatcher}/bin/quickcapture-gtk-watch'
  '';
in pkgs.writeShellScriptBin "quickcapture" ''
  export PATH="${pkgs.lib.makeBinPath tools}:$PATH"
  umask 077
  log="$XDG_RUNTIME_DIR/quickcapture.log"
  if [[ "$1" == --log ]]; then
    ${pkgs.coreutils}/bin/tail -n 80 "$log"
    exit $?
  fi
  export QUICKCAPTURE_OUTPUT="$1"
  qs=${pkgs.quickshell}/bin/qs
  config=${config}/shell.qml
  exec 9>"$XDG_RUNTIME_DIR/quickcapture.lock"
  ${pkgs.util-linux}/bin/flock -w 5 9 || exit 1
  if "$qs" -p "$config" ipc call quickcapture activate 9>&- >/dev/null 2>&1; then
    exit 0
  fi
  echo "Starting Quickcapture on $QUICKCAPTURE_OUTPUT" >>"$log"
  "$qs" -p "$config" -n -d 9>&- >>"$log" 2>&1 || {
    notify-send "Quickcapture could not start" "Run quickcapture --log for details."
    exit 1
  }
  for ((i=0; i<60; i++)); do
    if "$qs" -p "$config" ipc call quickcapture ping 9>&- >/dev/null 2>&1; then
      exit 0
    fi
    ${pkgs.coreutils}/bin/sleep 0.05
  done
  exit 1
''
