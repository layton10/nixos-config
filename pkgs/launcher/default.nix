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
  clientSource = pkgs.writeText "quicklauncher-send.c" ''
    #include <stdio.h>
    #include <string.h>
    #include <sys/socket.h>
    #include <sys/un.h>
    #include <unistd.h>

    int main(int argc, char **argv) {
        struct sockaddr_un addr = { .sun_family = AF_UNIX };
        if (argc != 3 || strlen(argv[1]) >= sizeof addr.sun_path) return 1;
        strcpy(addr.sun_path, argv[1]);
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0 || connect(fd, (struct sockaddr *)&addr, sizeof addr)) return 1;
        char line[256];
        int n = snprintf(line, sizeof line, "%s\n", argv[2]);
        if (n < 1 || n >= (int)sizeof line || send(fd, line, n, MSG_NOSIGNAL) != n) return 1;
        // Never retry a delivered toggle, even if the shell exits before acknowledging it.
        alarm(2);
        char ack;
        return read(fd, &ack, 1) == 1 && ack == '1' ? 0 : 2;
    }
  '';
  client = pkgs.runCommandCC "quicklauncher-send" {} ''
    $CC -O2 -Wall ${clientSource} -o "$out"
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
  export QUICKLAUNCHER_SOCKET="$XDG_RUNTIME_DIR/quicklauncher-${builtins.substring 0 16 (builtins.baseNameOf (toString config))}.sock"
  unset QUICKLAUNCHER_PRELOAD
  case "$1" in
    --status) exec "$qs" -p "$config" ipc call quicklauncher status ;;
    --stop) exec "$qs" -p "$config" ipc call quicklauncher stop 9>&- ;;
    --preload) method=ping; export QUICKLAUNCHER_PRELOAD=1 ;;
    --show) method=openLauncher ;;
    ""|--toggle) method=toggle ;;
    *) echo "Usage: quicklauncher [--preload|--show [OUTPUT]|--toggle|--status|--stop]" >&2; exit 2 ;;
  esac
  unset QUICKLAUNCHER_OUTPUT
  args=()
  command=$method
  if [[ "$method" == openLauncher && "$2" =~ ^[a-zA-Z0-9_.:-]{1,128}$ ]]; then
    export QUICKLAUNCHER_OUTPUT="$2"
    method=openOn
    args=("$2")
    command="openOn $2"
  fi
  if [[ -S "$QUICKLAUNCHER_SOCKET" ]]; then
    ${client} "$QUICKLAUNCHER_SOCKET" "$command" && exit 0
    status=$?
    if ((status != 1)); then exit "$status"; fi
  fi
  # Serialize the check and launch. Never pass this lock into the daemon.
  exec 9>"$XDG_RUNTIME_DIR/quicklauncher-start.lock" || exit 1
  ${pkgs.util-linux}/bin/flock -w 10 9 || exit 1
  if "$qs" -p "$config" ipc call quicklauncher "$method" "''${args[@]}" 9>&- >/dev/null 2>&1; then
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
