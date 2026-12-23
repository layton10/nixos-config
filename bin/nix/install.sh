#!/usr/bin/env bash
set -euo pipefail

export NEWT_COLORS='
root=white,gray
window=white,gray
border=cyan,gray
shadow=black,black
title=white,gray
button=black,cyan
actbutton=black,cyan
compactbutton=white,gray
checkbox=white,gray
actcheckbox=black,cyan
entry=white,black
disentry=lightgray,gray
label=white,gray
listbox=white,gray
actlistbox=black,cyan
sellistbox=black,cyan
actsellistbox=black,cyan
textbox=white,gray
acttextbox=white,gray
helpline=white,gray
roottext=white,gray
emptyscale=white,gray
fullscale=black,cyan
'

REPO_URL="https://github.com/hashedslasher/nixos-config.git"
DEFAULT_HM_URL="https://gitlab.com/hashedslasher/home-manager-config.git"

WORKDIR="/tmp/nixos-install"
FLAKE_DIR="/mnt/etc/nixos"

TTY_PALETTE_CHANGED=false
SOPS_SESSION_DIR=""
STAGED_SSH_DIR=""
TTY_RESTORE_BLACK="000000"

console_default_black() {
    local color value _rest rgb="" path
    for color in red grn blu; do
        path="/sys/module/vt/parameters/default_$color"
        if [[ ! -r "$path" ]] || ! IFS=, read -r value _rest < "$path"; then
            printf '000000'
            return
        fi
        if [[ ! "$value" =~ ^[0-9]{1,3}$ ]] || (( 10#$value > 255 )); then
            printf '000000'
            return
        fi
        printf -v value '%02x' "$((10#$value))"
        rgb+="$value"
    done
    printf '%s' "$rgb"
}

close_bitwarden() {
    if [[ -n "$SOPS_SESSION_DIR" && -d "$SOPS_SESSION_DIR/bitwarden" ]]; then
        BITWARDENCLI_APPDATA_DIR="$SOPS_SESSION_DIR/bitwarden" bw logout --nointeraction >/dev/null 2>&1 || true
        rm -rf -- "$SOPS_SESSION_DIR/bitwarden"
    fi
    unset BW_SESSION BITWARDENCLI_APPDATA_DIR
}

cleanup() {
    if [[ "$TTY_PALETTE_CHANGED" == true ]]; then
        printf '\033]P0%s\033[0m' "$TTY_RESTORE_BLACK" > /dev/tty || true
    fi
    close_bitwarden || true
    if [[ -n "$SOPS_SESSION_DIR" ]]; then
        rm -rf -- "$SOPS_SESSION_DIR" || true
    fi
    unset SOPS_AGE_KEY_FILE
    echo "Cleaning up..."
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [[ "${TERM:-}" == linux && -t 1 ]]; then
    tty_path=$(tty 2>/dev/null || true)
    if [[ "$tty_path" =~ ^/dev/tty[0-9]+$ ]]; then
        TTY_RESTORE_BLACK="${INSTALL_TTY_RESTORE_BLACK:-$(console_default_black)}"
        if [[ ! "$TTY_RESTORE_BLACK" =~ ^[[:xdigit:]]{6}$ ]]; then
            echo "Error: INSTALL_TTY_RESTORE_BLACK must be six hexadecimal RGB digits."
            exit 1
        fi
        TTY_PALETTE_CHANGED=true
        printf '\033]P0303030' > /dev/tty
        export NEWT_COLORS="${NEWT_COLORS//,gray/,black}"
    fi
fi

if (( EUID != 0 )); then
    whiptail --title "Error" --msgbox "Run the installer as root (sudo)." 10 60
    exit 1
fi

whiptail --title "Initialization" --msgbox "Cloning $REPO_URL" 15 60
rm -rf "$WORKDIR"
git clone "$REPO_URL" "$WORKDIR"

mapfile -t hosts < <(nix eval "$WORKDIR#nixosConfigurations" --apply 'builtins.attrNames' --json | jq -r '.[]')

MENU_OPTIONS=()
CREATE_OPT="Create host from profile template"

if [ ${#hosts[@]} -gt 0 ]; then
    for host in "${hosts[@]}"; do
        if [[ -s "$WORKDIR/hosts/$host/default.nix" ]]; then
            MENU_OPTIONS+=("$host" "")
        fi
    done
fi
MENU_OPTIONS+=("$CREATE_OPT" "")

host_choice=$(whiptail --title "Host selection" \
    --menu "Select or create a host:" 20 60 10 \
    "${MENU_OPTIONS[@]}" \
    3>&1 1>&2 2>&3) || exit 1

user_name=$(whiptail --inputbox "Enter a username for the primary user" 8 39 --title "Username" 3>&1 1>&2 2>&3) || exit 1

if whiptail --title "Home Manager" --yesno "Install my standalone Home Manager config?" 8 78; then
  hm_url="$DEFAULT_HM_URL"
else
  hm_url="0"
fi

handle_sops() {
    local target_host existing_key existing_pub host_age_pub
    local secrets_yaml sops_yaml decrypted_yaml updated_yaml temporary_config temporary_encrypted

    if [[ -n "$SOPS_SESSION_DIR" ]]; then
        rm -rf -- "$SOPS_SESSION_DIR/ssh" "$SOPS_SESSION_DIR/age-key.txt" \
            "$SOPS_SESSION_DIR/decrypted.yaml" "$SOPS_SESSION_DIR/updated.yaml" \
            "$SOPS_SESSION_DIR/sops-config.yaml" "$SOPS_SESSION_DIR/encrypted.yaml" || return 1
    else
        SOPS_SESSION_DIR=$(mktemp -d "${TMPDIR:-/tmp}/nixos-sops.XXXXXXXX") || return 1
    fi
    STAGED_SSH_DIR="$SOPS_SESSION_DIR/ssh"
    (umask 077; mkdir -p "$STAGED_SSH_DIR" "$SOPS_SESSION_DIR/bitwarden") || return 1
    chmod 700 "$STAGED_SSH_DIR" "$SOPS_SESSION_DIR/bitwarden" || return 1

    export BITWARDENCLI_APPDATA_DIR="$SOPS_SESSION_DIR/bitwarden"
    unset BW_SESSION
    if ! BW_SESSION=$(installer-bitwarden-login) || [[ -z "$BW_SESSION" ]]; then
        unset BW_SESSION
        return 1
    fi
    export BW_SESSION

    export SOPS_AGE_KEY_FILE="$SOPS_SESSION_DIR/age-key.txt"
    if ! (umask 077; bw get password SOPS --raw --nointeraction > "$SOPS_AGE_KEY_FILE") || [[ ! -s "$SOPS_AGE_KEY_FILE" ]]; then
        close_bitwarden
        whiptail --title "Bitwarden" --msgbox "Unable to retrieve the SOPS vault item." 10 60
        return 1
    fi
    close_bitwarden

    secrets_yaml="$WORKDIR/secrets/secrets.yaml"
    sops_yaml="$WORKDIR/.sops.yaml"
    decrypted_yaml="$SOPS_SESSION_DIR/decrypted.yaml"
    updated_yaml="$SOPS_SESSION_DIR/updated.yaml"
    temporary_config="$SOPS_SESSION_DIR/sops-config.yaml"
    temporary_encrypted="$SOPS_SESSION_DIR/encrypted.yaml"

    target_host="$host_choice"
    if [[ "$target_host" == "$CREATE_OPT" ]]; then
        target_host=$(whiptail --inputbox "Enter hostname for new host (needed for SOPS)" 10 50 --title "Hostname" 3>&1 1>&2 2>&3) || return 1
        if [[ ! "$target_host" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?$ || -e "$WORKDIR/hosts/$target_host" ]]; then
            whiptail --title "Hostname" --msgbox "Enter a valid unused hostname." 10 60
            return 1
        fi
        PREFILLED_HOSTNAME="$target_host"
    fi

    whiptail --infobox "Checking SOPS for existing host keys for $target_host..." 15 50
    if ! (umask 077; sops decrypt "$secrets_yaml" > "$decrypted_yaml"); then
        whiptail --title "SOPS" --msgbox "Unable to decrypt the repository secrets with the retrieved age key." 12 65
        return 1
    fi

    existing_key=$(TARGET_HOST="$target_host" yq eval -r '.hosts[strenv(TARGET_HOST)].private_key // ""' "$decrypted_yaml") || return 1
    existing_pub=$(TARGET_HOST="$target_host" yq eval -r '.hosts[strenv(TARGET_HOST)].public_key // ""' "$decrypted_yaml") || return 1

    if [[ -n "$existing_key" || -n "$existing_pub" ]]; then
        if [[ -z "$existing_key" || -z "$existing_pub" ]]; then
            whiptail --title "SOPS" --msgbox "The stored host key pair is incomplete. Restore the missing key before proceeding." 12 65
            return 1
        fi
        whiptail --infobox "Existing keys found for $target_host. Restoring..." 15 50
        (umask 077; printf '%s\n' "$existing_key" > "$STAGED_SSH_DIR/ssh_host_ed25519_key") || return 1
        printf '%s\n' "$existing_pub" > "$STAGED_SSH_DIR/ssh_host_ed25519_key.pub" || return 1
    else
        whiptail --infobox "No existing keys found for $target_host. Generating new pair..." 15 50
        ssh-keygen -t ed25519 -f "$STAGED_SSH_DIR/ssh_host_ed25519_key" -N "" || return 1

        if ! (umask 077; TARGET_HOST="$target_host" \
            PRIVATE_KEY_FILE="$STAGED_SSH_DIR/ssh_host_ed25519_key" \
            PUBLIC_KEY_FILE="$STAGED_SSH_DIR/ssh_host_ed25519_key.pub" \
            yq eval '.hosts[strenv(TARGET_HOST)] = {"private_key": load_str(strenv(PRIVATE_KEY_FILE)), "public_key": load_str(strenv(PUBLIC_KEY_FILE))}' \
                "$decrypted_yaml" > "$updated_yaml"); then
            return 1
        fi
        host_age_pub=$(ssh-to-age -i "$STAGED_SSH_DIR/ssh_host_ed25519_key.pub") || return 1
        cp "$sops_yaml" "$temporary_config" || return 1
        if ! grep -Fq "$host_age_pub" "$temporary_config"; then
            HOST_AGE_PUB="$host_age_pub" yq eval -i '.creation_rules[0].key_groups[0].age += [strenv(HOST_AGE_PUB)]' "$temporary_config" || return 1
        fi
        if ! (cd "$WORKDIR" && sops --config "$temporary_config" encrypt --filename-override secrets/secrets.yaml < "$updated_yaml" > "$temporary_encrypted"); then
            whiptail --title "SOPS" --msgbox "Unable to encrypt the updated host keys." 10 60
            return 1
        fi
        mv "$temporary_encrypted" "$secrets_yaml" || return 1
        mv "$temporary_config" "$sops_yaml" || return 1
        git -C "$WORKDIR" add secrets/secrets.yaml .sops.yaml || return 1
        git -C "$WORKDIR" commit -m "vault: backup ssh keys and register age key for $target_host" || true
    fi

    chmod 600 "$STAGED_SSH_DIR/ssh_host_ed25519_key" || return 1
    chmod 644 "$STAGED_SSH_DIR/ssh_host_ed25519_key.pub" || return 1
    rm -f -- "$SOPS_AGE_KEY_FILE" "$decrypted_yaml" "$updated_yaml" || return 1
    unset SOPS_AGE_KEY_FILE
    return 0
}

IS_OWNER=false

if whiptail --yesno "Retrieve SOPS key? (Select No to bypass if you are installing my config)" 15 50; then
    while true; do
        if handle_sops; then
            IS_OWNER=true
            break
        else
            if ! whiptail --yesno "Retry SOPS Bitwarden login?" 15 50; then
                break
            fi
        fi
    done
fi

hashed_password_str=""

if [[ "$IS_OWNER" == false ]]; then
    if [[ -n "$SOPS_SESSION_DIR" ]]; then
        close_bitwarden
        rm -rf -- "$SOPS_SESSION_DIR"
        SOPS_SESSION_DIR=""
        STAGED_SSH_DIR=""
    fi
    unset BW_SESSION SOPS_AGE_KEY_FILE BITWARDENCLI_APPDATA_DIR
    while true; do
        password=$(whiptail --passwordbox "Enter a password for $user_name (Outsider Setup):" 15 50 3>&1 1>&2 2>&3) || {
            whiptail --msgbox "You must set a password to avoid being locked out." 15 50
            continue
        }
        
        password_check=$(whiptail --passwordbox "Confirm password:" 15 50 3>&1 1>&2 2>&3) || continue
        
        if [[ "$password" == "$password_check" && -n "$password" ]]; then
            hash=$(printf '%s\n' "$password" | mkpasswd -m SHA-512 --stdin)
            hashed_password_str="hashedPassword = \"$hash\";"
            break
        else
            whiptail --msgbox "Passwords do not match or are empty. Try again." 15 50
        fi
    done
fi

DRIVE_ARRAY=()
while read -r name size type; do
    if [[ "$type" == "disk" ]]; then
        DRIVE_ARRAY+=("$name" "$size")
    fi
done < <(lsblk -lno NAME,SIZE,TYPE)

if [[ ${#DRIVE_ARRAY[@]} -eq 0 ]]; then
    echo "Error: No drives found."
    exit 1
fi

disk_name=$(whiptail --title "Disk Selection" \
                  --menu "Choose a disk:" \
                  15 50 6 \
                  "${DRIVE_ARRAY[@]}" \
                  3>&1 1>&2 2>&3) || exit 1

disk_name=$(echo "$disk_name" | xargs)
install_drive="/dev/$disk_name"

if ! whiptail --yesno "This will wipe $install_drive. Continue?" 15 50 --defaultno; then
  exit 1
fi

create_host() {
    if [[ -n "${PREFILLED_HOSTNAME:-}" ]]; then
        host_name="$PREFILLED_HOSTNAME"
    else
        host_name=$(whiptail --inputbox "Enter hostname for new host" 8 39 --title "Hostname" 3>&1 1>&2 2>&3) || exit 1
    fi

    if [[ ! "$host_name" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?$ || -e "$WORKDIR/hosts/$host_name" ]]; then
        whiptail --title "Hostname" --msgbox "Enter a valid unused hostname." 10 60
        exit 1
    fi

    channel_val=$(whiptail --title "Packages" \
        --menu "Select primary package type" 20 60 10 \
        "stable" "" \
        "unstable" "" \
        3>&1 1>&2 2>&3) || exit 1

    jq --arg h "$host_name" --arg c "$channel_val" \
        '.[$h] = $c' "$WORKDIR/hosts/hosts.json" >"$WORKDIR/hosts/hosts.tmp.json" &&
        mv "$WORKDIR/hosts/hosts.tmp.json" "$WORKDIR/hosts/hosts.json"

    mapfile -t profiles < <(find "$WORKDIR/profiles" -mindepth 1 -maxdepth 1 -type f -name '*.nix' -printf '%f\n' | sort)
    
    PROFILE_OPTS=()
    for prof in "${profiles[@]}"; do
        PROFILE_OPTS+=("${prof%.nix}" "")
    done

    profile=$(whiptail --title "Profile selection" \
        --menu "Select profile:" 20 60 10 \
        "${PROFILE_OPTS[@]}" \
        3>&1 1>&2 2>&3) || exit 1

    persist_home_str=""
    hm_activate_str=""

    if whiptail --title "Persistence" --yesno "Persist main user home directory?" 8 50; then
        persist_home_str="environment.persistence.\"/persist\" = {
    directories = [
      \"/home/$user_name\"
    ];
  };"
    elif [[ "$hm_url" != "0" ]]; then
        hm_activate_str="homeActivate = true;"
    fi

    local state_version
    if ! state_version=$(git ls-remote --heads --exit-code --sort=-v:refname https://github.com/NixOS/nixpkgs 'nixos-[0-9][0-9].[0-9][0-9]' \
        | awk 'NR == 1 { sub(/^refs\/heads\/nixos-/, "", $2); print $2 }'); then
        whiptail --title "Error" --msgbox "Unable to fetch the latest NixOS release." 10 60
        exit 1
    fi

    if [[ ! "$state_version" =~ ^[0-9]{2}\.[0-9]{2}$ ]]; then
        whiptail --title "Error" --msgbox "Invalid NixOS state version returned." 10 60
        exit 1
    fi

    mkdir -p "$WORKDIR/hosts/$host_name"

    cat <<EOF >"$WORKDIR/hosts/$host_name/default.nix"
{ config, pkgs, lib, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ../../disk/btrfs-impermanence.nix
    ../../profiles/$profile.nix
  ];

  networking.hostName = "$host_name";
  installDisk = "$install_drive";

  users.users.$user_name = {
    isNormalUser = true;
    description = "$user_name";
    extraGroups = [ "networkmanager" "wheel" "video" "audio" ];
    $hashed_password_str
    $hm_activate_str
  };

  $persist_home_str

  system.stateVersion = "$state_version";
}
EOF
}



if [[ "$host_choice" == "$CREATE_OPT" ]]; then
  create_host
else
  if [[ -n "${PREFILLED_HOSTNAME:-}" ]]; then
      host_name="$PREFILLED_HOSTNAME"
  else
      host_name="$host_choice"
  fi
  
  HOST_DIR="$WORKDIR/hosts/$host_name"
  sed -i "s|installDisk = \".*\";|installDisk = \"$install_drive\";|" "$HOST_DIR/default.nix"
  
  if [[ "$IS_OWNER" == false && -n "$hashed_password_str" ]]; then
      sed -i "s|hashedPassword = \".*\";|$hashed_password_str|" "$HOST_DIR/default.nix"
  fi
fi

HOST_DIR="$WORKDIR/hosts/$host_name"
whiptail --title "Installing" --infobox "Generating hardware config..." 15 50
nixos-generate-config --show-hardware-config --no-filesystems >"$HOST_DIR/hardware-configuration.nix"

git -C "$WORKDIR" add .

if ! configured_drive=$(nix eval --raw "$WORKDIR#nixosConfigurations.$host_name.config.installDisk") || [[ "$configured_drive" != "$install_drive" ]]; then
    whiptail --title "Error" --msgbox "The evaluated installation disk does not match the selected disk. Aborting before formatting." 12 65
    exit 1
fi

whiptail --title "Installing" --infobox "Formatting disk with Disko..." 15 50
sudo nix --experimental-features "nix-command flakes" run github:nix-community/disko/latest -- \
    --yes-wipe-all-disks \
    --mode disko \
    --flake "$WORKDIR#$host_name"

if [[ "$IS_OWNER" == true ]]; then
    PERSIST_SSH_DIR="/mnt/persist/etc/ssh"
    install -d -m 755 "$PERSIST_SSH_DIR"
    install -m 600 "$STAGED_SSH_DIR/ssh_host_ed25519_key" "$PERSIST_SSH_DIR/ssh_host_ed25519_key"
    install -m 644 "$STAGED_SSH_DIR/ssh_host_ed25519_key.pub" "$PERSIST_SSH_DIR/ssh_host_ed25519_key.pub"
fi

whiptail --title "Installing" --infobox "Installing NixOS..." 15 50
mkdir -p /mnt/etc
cp -r "$WORKDIR" "$FLAKE_DIR"
sudo nixos-install --flake "$FLAKE_DIR#$host_name" --no-root-passwd

if [[ "$hm_url" != "0" ]]; then
    whiptail --title "Installing" --infobox "Cloning $hm_url..." 15 50
    PERSIST_HOME="/mnt/persist/home/$user_name"

    mkdir -p "$PERSIST_HOME/.config"
    mkdir -p "$PERSIST_HOME/.local/state/nix/profiles"

    git clone "$hm_url" "$PERSIST_HOME/.config/home-manager"

    whiptail --title "Installing" --infobox "Installing home manager..." 15 50
    
    nixos-enter -- su - "$user_name" <<EOF
set -e
nix run home-manager/release-25.05 \
  --extra-experimental-features "nix-command flakes" \
  -- switch --flake "/persist/home/$user_name/.config/home-manager"
EOF

    if [ -d "/mnt/home/$user_name/.local/state/nix/profiles/" ]; then
        cp -a "/mnt/home/$user_name/.local/state/nix/profiles/"* "$PERSIST_HOME/.local/state/nix/profiles/" 2>/dev/null || true
    fi
    nixos-enter --command "chown -R $user_name:users /persist/home/$user_name"
fi

whiptail --title "Complete" --msgbox "Installation complete! You can now reboot." 15 50

