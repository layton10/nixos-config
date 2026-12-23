import json
import os
import re
import subprocess
import sys

import pexpect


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
    args = ["login", email]
    if method != "auto":
        args += ["--method", method]
    child_env = dict(env, NO_COLOR="1", TERM="xterm")
    child = pexpect.spawn("bw", args, env=child_env, encoding="utf-8",
                          codec_errors="replace", timeout=120, echo=False)
    try:
        prompts = {
            "master": re.compile(r"master password\s*:", re.I),
            "code": re.compile(r"(?:two[- ]step login|verification|authentication|email|authenticator|new device|yubikey)[^:\r\n]*(?:code|token|otp)\s*:", re.I),
            "method": re.compile(r"two[- ]step login method\s*:", re.I),
            "challenge": re.compile(r"(?:captcha|additional authentication|client[_ ]secret)[^:\r\n]*:", re.I),
            "email": re.compile(r"email address\s*:", re.I),
            "eof": pexpect.EOF,
            "timeout": pexpect.TIMEOUT,
        }
        while True:
            names = list(prompts)
            event = names[child.expect(list(prompts.values()))]
            if event == "master":
                del prompts[event]
                child.sendline(master_password)
            elif event == "code":
                del prompts[event]
                code = required("--passwordbox",
                                "Enter the verification code requested by Bitwarden. "
                                "Check your email or authenticator, or touch your YubiKey (OTP).")
                child.sendline(code)
                del code
            elif event == "method":
                raise LoginFailed("Bitwarden requires a two-step method. Retry and select an enabled method explicitly.")
            elif event == "challenge":
                raise LoginFailed("Bitwarden requested an additional authentication challenge. "
                                  "Retry using your personal API key if appropriate.")
            elif event == "email":
                del prompts[event]
                child.sendline(email)
            elif event == "eof":
                child.close()
                if child.exitstatus != 0:
                    report_failure(child.before, "Bitwarden login failed. Check the account, credentials, selected two-step method, and network connection.")
                return
            else:
                report_failure(child.before, "Bitwarden did not finish authentication. The installer submits each credential only once; check the connection or retry with a fresh verification code.")
    finally:
        if child.isalive():
            child.close(force=True)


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
    except Cancelled:
        sys.exit(1)
    except LoginFailed as exc:
        try:
            dialog("--msgbox", str(exc))
        except Cancelled:
            pass
        sys.exit(1)
    except (OSError, subprocess.SubprocessError, pexpect.ExceptionPexpect):
        try:
            dialog("--msgbox", "Unable to communicate with Bitwarden. Check the connection and retry.")
        except Cancelled:
            pass
        sys.exit(1)
