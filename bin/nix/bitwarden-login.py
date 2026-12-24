import json
import os
import re
import subprocess
import sys


class Cancelled(Exception):
    pass


class LoginFailed(Exception):
    pass


def dialog(kind, message, height=12, width=64, options=()):
    with open("/dev/tty", "rb") as terminal_in, open("/dev/tty", "wb") as terminal_out:
        result = subprocess.run(
            ["whiptail", "--title", "Bitwarden", kind, message,
             str(height), str(width), *options],
            stdin=terminal_in,
            stdout=terminal_out,
            stderr=subprocess.PIPE,
            text=True,
            check=False,
        )
    if result.returncode:
        raise Cancelled
    return result.stderr.rstrip("\r\n")


def required(kind, message, height=12, width=64):
    value = dialog(kind, message, height, width)
    if not value:
        raise LoginFailed("A required login field was empty.")
    return value


def run_bw(args, env):
    return subprocess.run(
        ["bw", *args],
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=False,
        timeout=120,
    )


def report_failure(output, fallback):
    if re.search(r"too many (?:login |authentication |sign[- ]in )?(?:attempts|requests)|rate[- ]limit|(?:http|status(?: code)?)\s*[:=]?\s*429",
                 output or "", re.I):
        raise LoginFailed("Bitwarden reports too many attempts or requests. Stop retrying and wait for the server restriction to clear.")
    raise LoginFailed(fallback)


def login_interactive(email, master_password, method, env):
    args = [
        "bw", "login", email, "--passwordenv", "INSTALLER_BW_PASSWORD",
        "--quiet",
    ]
    if method != "auto":
        args += ["--method", method]

    dialog(
        "--msgbox",
        "Bitwarden will now open its terminal authentication prompt. "
        "If a verification code is required, enter it there. "
        "The installer will resume automatically after sign-in.",
        12, 70,
    )

    # The caller captures stdout to obtain only the vault session key.
    # Give the CLI the controlling TTY so its interactive prompts are visible.
    with open("/dev/tty", "r+b", buffering=0) as terminal:
        terminal.write(b"\nBitwarden authentication (complete any prompts below):\n")
        result = subprocess.run(
            args,
            env=dict(env, INSTALLER_BW_PASSWORD=master_password),
            stdin=terminal,
            stdout=terminal,
            stderr=terminal,
            check=False,
        )

    if result.returncode:
        raise LoginFailed(
            "Bitwarden sign-in failed. Check the terminal error and your "
            "credentials or verification method. If rate limited, wait before retrying."
        )


def main():
    env = os.environ.copy()
    env.pop("BW_SESSION", None)
    env.pop("BW_NOINTERACTION", None)
    env.pop("BW_CLIENTID", None)
    env.pop("BW_CLIENTSECRET", None)

    status = run_bw(["status", "--nointeraction"], env)
    state = {}
    if status.returncode == 0:
        try:
            state = json.loads(status.stdout)
        except (ValueError, TypeError):
            pass

    if isinstance(state, dict) and state.get("status") in ("locked", "unlocked"):
        master_password = required("--passwordbox", "Enter your Bitwarden master password to unlock the existing login:")
    else:
        method = dialog(
            "--menu", "Select your Bitwarden sign-in method:", 19, 73,
            ("6",
             "auto", "Automatic / no preferred two-step method",
             "0", "Authenticator app (TOTP)",
             "1", "Email verification",
             "3", "YubiKey OTP",
             "api", "Personal API key (FIDO2/Duo/SSO accounts)"),
        )

        if method == "api":
            dialog("--msgbox", "Use your own personal Bitwarden API key obtained from your vault. "
                  "The master password is still required to unlock the vault.")
            key_id = required("--inputbox", "Enter your personal API client ID:")
            key_secret = required("--passwordbox", "Enter your personal API client secret:")
            result = run_bw(["login", "--apikey", "--nointeraction"],
                            dict(env, BW_CLIENTID=key_id, BW_CLIENTSECRET=key_secret))
            del key_secret, key_id
            if result.returncode:
                report_failure(result.stdout + result.stderr, "Bitwarden API key login failed.")
            master_password = required("--passwordbox", "Enter your Bitwarden master password:")
        else:
            email = required("--inputbox", "Enter your Bitwarden account email:", 10)
            master_password = required("--passwordbox", "Enter your Bitwarden master password:")
            login_interactive(email, master_password, method, env)

    result = run_bw(["unlock", "--passwordenv", "INSTALLER_BW_PASSWORD",
                     "--raw", "--nointeraction"],
                    dict(env, INSTALLER_BW_PASSWORD=master_password))
    del master_password
    session = result.stdout.strip()
    if result.returncode or not session:
        report_failure(result.stdout + result.stderr, "Bitwarden login succeeded, but the vault could not be unlocked.")
    sys.stdout.write(session)


if __name__ == "__main__":
    try:
        main()
    except (Cancelled, KeyboardInterrupt):
        sys.exit(1)
    except LoginFailed as exc:
        try:
            dialog("--msgbox", str(exc))
        except Cancelled:
            pass
        sys.exit(1)
    except (OSError, subprocess.SubprocessError):
        try:
            dialog("--msgbox", "Unable to communicate with Bitwarden. Check the connection and retry.")
        except Cancelled:
            pass
        sys.exit(1)
