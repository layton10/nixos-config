{ config, lib, pkgs-unstable, inputs, ... }:
let
  inherit (pkgs-unstable) protobuf;
  # Shadow the packaged Graphite theme only in Pinnacle's XDG search path.
  # Leave the selected theme and the user's GTK settings untouched.
  graphite = inputs.themes.packages.${pkgs-unstable.stdenv.hostPlatform.system}.graphite-dark;
  panelTheme = pkgs-unstable.runCommand "pinnacle-graphite-selection" { } ''
    mkdir -p "$out"
    cp -rL ${graphite}/share/themes/Graphite-Dark-Neutral/. "$out/"
    chmod -R u+w "$out"
    for sheet in "$out"/gtk-{3,4}.0/gtk{,-dark}.css; do
      cat >> "$sheet" <<'CSS'

    /* Preserve contrast for both focused and inactive selections. */
    window .view:selected,
    window .view:selected:hover,
    window .view:selected:backdrop,
    window iconview:selected,
    window treeview.view:selected:not(.progressbar):not(.trough),
    window .view row:selected,
    window .view gridview > child:selected,
    window gridview.view > child:selected,
    window listview.view > row:selected,
    .thunar .standard-view .view:selected,
    .thunar .sidebar .view:selected {
      color: #ffffff;
      background-image: none;
      background-color: #505050;
      text-shadow: none;
      box-shadow: none;
    }
    window .view:selected label,
    window .view row:selected label,
    window gridview.view > child:selected label,
    window listview.view > row:selected label,
    .thunar .view:selected label {
      color: #ffffff;
      background-color: transparent;
      text-shadow: none;
    }
    CSS
    done
  '';
  # Smithay checks layer sizes before dispatching the surface commit to
  # Pinnacle. Register the size correction first, then mark VibePanel
  # surfaces when their layer namespace is available.
  layerFix = pkgs-unstable.writeText "pinnacle-vibepanel-size.rs" ''
    struct VibePanelLayer(std::sync::Mutex<String>);

    fn mark_panel_layer(surface: &WlSurface, namespace: &str) {
        compositor::with_states(surface, |states| {
            if let Some(tag) = states.data_map.get::<VibePanelLayer>() {
                *tag.0.lock().unwrap() = namespace.to_owned();
            } else if namespace == "vibepanel" || namespace.starts_with("vibepanel-") {
                states.data_map.insert_if_missing_threadsafe(|| {
                    VibePanelLayer(std::sync::Mutex::new(namespace.to_owned()))
                });
            }
        });
    }

    fn install_panel_size_hook(surface: &WlSurface) {
        compositor::add_pre_commit_hook::<State, _>(surface, |_, _, wl| {
            compositor::with_states(wl, |states| {
                let Some(tag) = states.data_map.get::<VibePanelLayer>() else { return };
                let name = tag.0.lock().unwrap();
                if name.as_str() != "vibepanel" && !name.starts_with("vibepanel-") {
                    return;
                }
                let mut cache = states.cached_state.get::<wlr_layer::LayerSurfaceCachedState>();
                let old = cache.current().size;
                let pending = cache.pending();
                let mut corrected = false;
                // Keep 0 for a fully stretched axis. For a first commit
                // with no size history, match gtk4-layer-shell's 200 px default.
                if pending.size.w == 0 && !pending.anchor.anchored_horizontally() {
                    pending.size.w = if old.w > 0 { old.w } else { 200 };
                    corrected = true;
                }
                if pending.size.h == 0 && !pending.anchor.anchored_vertically() {
                    pending.size.h = if old.h > 0 { old.h } else { 200 };
                    corrected = true;
                }
                if corrected {
                    debug!("VibePanel size correction: {} {}x{}", name.as_str(), pending.size.w, pending.size.h);
                }
            });
        });
    }
  '';
  # ext-workspace has no window-count field. Annotate the exported name
  # for occupied tags, retaining the actual numeric tag names and IDs.
  countTags = pkgs-unstable.writeText "tag-counts.rs" ''
    let mut counts: HashMap<TagId, u32> = HashMap::new();
    for window in &state.pinnacle.windows {
        window.with_state(|win| {
            for tag in &win.tags {
                *counts.entry(tag.id()).or_default() += 1;
            }
        });
    }
  '';
  decodeTags = pkgs-unstable.writeText "panel-tag-counts.rs" ''
    fn pinnacle_workspaces(mut model: ExtWorkspaceModel) -> (Vec<WorkspaceMeta>, WorkspaceSnapshot) {
        let mut counts = HashMap::new();
        for ws in &mut model.workspaces {
            if let Some((label, value)) = ws.name.rsplit_once(" •")
                && let Ok(count) = value.parse::<u32>()
            {
                counts.insert(ws.id, count);
                ws.name = label.to_owned();
            }
        }
        let (metas, mut snapshot) = workspaces_from_model(&model);
        snapshot.occupancy_known = true;
        for meta in &metas {
            let id = meta.id;
            let count = counts.get(&id).copied().unwrap_or(0);
            snapshot.window_counts.insert(id, count);
            if count > 0 {
                snapshot.occupied_workspaces.insert(id);
            }
            if let Some(output) = &meta.output {
                let local = snapshot.per_output.entry(output.clone()).or_default();
                local.window_counts.insert(id, count);
                if count > 0 {
                    local.occupied_workspaces.insert(id);
                }
            }
        }
        (metas, snapshot)
    }
  '';
  pinnacle = pkgs-unstable.pinnacle.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      # A panel activation replaces the view only on the selected output.
      substituteInPlace src/handlers/ext_workspace.rs \
        --replace-fail 'crate::api::tag::set_active(self, &tag, Some(true));' 'crate::api::tag::switch_to(self, &tag);'
      sed -i '/^pub fn refresh(state: &mut State) {/r ${countTags}' src/protocol/ext_workspace.rs
      substituteInPlace src/protocol/ext_workspace.rs \
        --replace-fail 'refresh_workspace(protocol_state, &output, &tag);' 'refresh_workspace(protocol_state, &output, &tag, counts.get(&tag.id()).copied().unwrap_or(0));' \
        --replace-fail '    tag: &Tag,' '    tag: &Tag, count: u32,' \
        --replace-fail 'let mut state = ext_workspace_handle_v1::State::empty();' 'let mut name = tag.name(); if count > 0 { name.push_str(&format!(" •{count}")); } let mut state = ext_workspace_handle_v1::State::empty();' \
        --replace-fail 'let mut state_changed = false;' 'let mut state_changed = data.name != name; if state_changed { data.name = name; }' \
        --replace-fail 'name: tag.name(),' 'name,' \
        --replace-fail 'instance.id(data.id.clone());' '// The stable ID was already sent when the handle was created.'
      cat ${layerFix} >> src/handlers.rs
      substituteInPlace src/handlers.rs \
        --replace-fail 'self.pinnacle.add_default_dmabuf_pre_commit_hook(surface);' 'self.pinnacle.add_default_dmabuf_pre_commit_hook(surface); install_panel_size_hook(surface);' \
        --replace-fail 'let output = output' 'mark_panel_layer(surface.wl_surface(), &namespace); let output = output'
      # GTK 3 consults the default KDE decoration mode before Lua runs.
      substituteInPlace src/handlers/decoration.rs \
        --replace-fail '.unwrap_or(org_kde_kwin_server_decoration::Mode::Client)' '.unwrap_or(org_kde_kwin_server_decoration::Mode::Server)'
      substituteInPlace src/state.rs \
        --replace-fail 'org_kde_kwin_server_decoration_manager::Mode::Client,' 'org_kde_kwin_server_decoration_manager::Mode::Server,' \
        --replace-fail 'fn disconnected(&self, _client_id: ClientId, _reason: DisconnectReason) {}' 'fn disconnected(&self, client: ClientId, reason: DisconnectReason) { if let DisconnectReason::ProtocolError(error) = reason { warn!("Pinnacle Wayland protocol error for {client:?}: {error:?}"); } }'
    '';
  });

  # Keep the menu above the click catcher so outside clicks dismiss it.
  panel = pkgs-unstable.vibepanel.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      generic=crates/vibepanel/src/services/compositor/generic.rs
      substituteInPlace "$generic" \
        --replace-fail 'let (workspaces, snapshot) = workspaces_from_model(&model);' 'let (workspaces, snapshot) = pinnacle_workspaces(model);'
      cat ${decodeTags} >> "$generic"
      widgets=crates/vibepanel/src/widgets
      substituteInPlace "$widgets/layer_shell_popover.rs" \
        --replace-fail 'if CompositorManager::global().backend_name() == "Hyprland" {' 'if std::env::var_os("VIBEPANEL_PINNACLE").is_some() || CompositorManager::global().backend_name() == "Hyprland" {' \
        --replace-fail 'window.set_layer(Layer::Top);' 'window.set_layer(Layer::Overlay);'
      substituteInPlace "$widgets/quick_settings/window.rs" \
        --replace-fail 'window.set_layer(Layer::Top);' 'window.set_layer(Layer::Overlay);'
      substituteInPlace "$widgets/workspaces.rs" \
        --replace-fail '.filter(|ws| display_ids.contains(&ws.id))' '.filter(|ws| ws.name != "parked" && display_ids.contains(&ws.id))'
    '';
  });
  panelLauncher = pkgs-unstable.writeShellScriptBin "pinnacle-vibepanel" ''
    export VIBEPANEL_PINNACLE=1
    exec ${panel}/bin/vibepanel "$@"
  '';
  # SDDM starts the compositor through a user service. Restore the login
  # profile paths before Pinnacle starts, so its child processes inherit them.
  session = pkgs-unstable.writeShellScript "pinnacle-login" ''
    nixState="''${XDG_STATE_HOME:-$HOME/.local/state}/nix"
    export PATH="/run/wrappers/bin:$nixState/profile/bin:$nixState/profiles/home-manager/bin:$HOME/.local/bin:$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin:''${PATH:-}"
    export XDG_CONFIG_HOME="''${XDG_CONFIG_HOME:-$HOME/.config}"
    configDir="$XDG_CONFIG_HOME/pinnacle"
    if [ -r "$HOME/.config/pinnacle/pinnacle.toml" ]; then
      configDir="$HOME/.config/pinnacle"
    fi
    export PINNACLE_CONFIG_DIR="$configDir"
    export XDG_DATA_DIRS="/etc/pinnacle/share:$nixState/profile/share:$nixState/profiles/home-manager/share:$HOME/.nix-profile/share:/run/current-system/sw/share:/etc/profiles/per-user/$USER/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
    echo "Pinnacle session config: $configDir/pinnacle.toml" >&2
    exec ${pinnacle}/bin/pinnacle --session --config-dir "$configDir"
  '';
  # Use the Lua API and protocol files from the same build as the compositor.
  luaConfig = pkgs-unstable.writeShellScriptBin "pinnacle-lua-config" ''
    export XDG_DATA_DIRS="${pinnacle.lua-client-api}/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
    export PATH="${protobuf}/bin:$PATH"
    exec ${pinnacle.luaEnv}/bin/lua "$@"
  '';
in
{
  options.apps.pinnacle.enable = lib.mkEnableOption "Pinnacle Wayland session";

  config = lib.mkIf config.apps.pinnacle.enable {
    modules.wallpaper.enable = true;
    environment.etc."pinnacle/share/themes/Graphite-Dark-Neutral".source = panelTheme;
    # Only Pinnacle adds this directory to its XDG config search path.
    environment.etc."pinnacle/xdg/walker/config.toml".text = builtins.replaceStrings
      [ "force_keyboard_focus = false" ] [ "force_keyboard_focus = true" ]
      (builtins.readFile ../walker/config/config.toml);
    environment.systemPackages = [ pinnacle luaConfig panelLauncher protobuf pinnacle.lua-client-api ];
    environment.pathsToLink = [ "/share/pinnacle" ];
    services.displayManager.sessionPackages = [ pinnacle ];

    # The packaged pinnacle.desktop starts pinnacle-session, which calls
    # systemctl --user for these two units. SDDM starts them only on demand.
    systemd.user.services.pinnacle = {
      description = "Pinnacle Wayland compositor";
      bindsTo = [ "graphical-session.target" ];
      wants = [ "graphical-session-pre.target" ];
      after = [ "graphical-session-pre.target" ];
      before = [ "graphical-session.target" ];
      serviceConfig = {
        Type = "notify";
        Slice = "session.slice";
        ExecStart = "${session}";
      };
    };

    systemd.user.targets.pinnacle-shutdown = {
      description = "End the Pinnacle graphical session";
      conflicts = [ "graphical-session.target" "graphical-session-pre.target" ];
      after = [ "graphical-session.target" "graphical-session-pre.target" ];
      unitConfig = {
        DefaultDependencies = false;
        StopWhenUnneeded = true;
      };
    };
  };
}
