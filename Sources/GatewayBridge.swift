import Foundation

/// A separate, short-lived OpenSSH master on the gateway for each terminal or SFTP
/// connection. The Mac can answer the master's real AskPass prompts before
/// any terminal input or binary SFTP traffic is released to the node.
enum GatewayBridge {
    static func command(
        token: String, terminal: Bool, host: String, user: String, port: Int, directoryCommand: String?,
        indexCommand: String? = nil
    ) -> String {
        let words = [
            script, "kite-gateway", token, terminal ? "tty" : (indexCommand == nil ? "sftp" : "index"),
            host, user, String(port), terminal ? directoryCommand ?? "" : indexCommand ?? "",
        ]
        return "exec sh -c " + words.map(SSHLaunch.shellWord).joined(separator: " ")
    }

    // No credentials in this command, the script on disk or the environment.
    // Only the shell builtins read and printf handle replies, via a private
    // FIFO, until the master has authenticated and the protocol switches.
    private static let script = #"""
        set +x
        set +a
        set -eu
        umask 077
        unset kd_reply
        token=$1
        kind=$2
        host=$3
        user=$4
        port=$5
        command=$6
        saved=
        work=
        worker=
        session=
        cleanup() {
            trap '' HUP INT TERM
            trap - 0
            set +e
            if [ -n "$session" ]; then kill "$session" 2>/dev/null; fi
            if [ -n "$worker" ]; then
                printf '%s\n' '-' >&3
                kill "$worker" 2>/dev/null
            fi
            if [ -n "$work" ]; then
                if [ -S "$work/socket" ]; then
                    ssh -S "$work/socket" -oProxyCommand=false -oBatchMode=yes -O exit -- "$host" </dev/null >/dev/null 2>&1
                fi
                rm -f "$work/ask" "$work/request" "$work/answer" "$work/socket" "$work/diagnostic"
                rmdir "$work" 2>/dev/null
            fi
            if [ -n "$saved" ]; then stty "$saved" 2>/dev/null; fi
        }
        error() {
            printf '\n%s ERROR %s\n' "$token" "$1"
            exit 255
        }
        trap cleanup 0
        trap 'cleanup; exit 255' HUP INT TERM
        if [ "$kind" = tty ]; then
            saved=$(stty -g) || error '网关无法读取终端状态'
            stty raw -echo || error '网关无法关闭终端回显'
        fi
        printf '\n%s NODE\n' "$token"
        work=$(mktemp -d /tmp/kitedesk.XXXXXXXXXX) || error '网关无法创建临时连接目录'
        mkfifo "$work/request" "$work/answer" || error '网关无法创建验证管道'
        cat >"$work/ask" <<'KITE_ASKPASS'
        #!/bin/sh
        set +x
        set +a
        unset kd_reply
        work=${0%/*}
        case ${SSH_ASKPASS_PROMPT:-} in
            confirm|none) mode=$SSH_ASKPASS_PROMPT ;;
            *) mode=normal ;;
        esac
        prompt=$(printf '%s' "$1" | od -An -v -tx1 | tr -d '[:space:]') || exit 1
        [ -n "$prompt" ] && [ "${#prompt}" -le 24000 ] || exit 1
        printf 'ASK %s %s\n' "$mode" "$prompt" >"$work/request" || exit 1
        IFS= read -r kd_reply <"$work/answer" || exit 1
        case $kd_reply in
            +*) printf '%s\n' "${kd_reply#+}" ;;
            *) exit 1 ;;
        esac
        KITE_ASKPASS
        chmod 700 "$work/ask" || error '网关无法启用 SSH 验证'
        [ -x "$work/ask" ] || error '网关的临时目录禁止执行 SSH 验证程序'
        set -- -S "$work/socket" -oClearAllForwardings=yes -oForwardAgent=no -oForwardX11=no -oPermitLocalCommand=no
        if [ -n "$user" ]; then set -- "$@" -l "$user"; fi
        if [ "$port" != 0 ]; then set -- "$@" -p "$port"; fi
        exec 3<>"$work/answer"
        (
            exec 3>&-
            export SSH_ASKPASS="$work/ask" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
            set -- ssh -M -N -f "$@" -oControlPersist=30 -oConnectTimeout=12 -oConnectionAttempts=1 -oBatchMode=no \
                -oStrictHostKeyChecking=ask -oNumberOfPasswordPrompts=2 \
                -oPreferredAuthentications=publickey,password,keyboard-interactive -- "$host"
            if command -v setsid >/dev/null 2>&1; then set -- setsid "$@"; fi
            # Keep protocol frames separate from stderr. Report only a fixed
            # diagnostic category, never echo prompts, usernames or banners.
            if LC_ALL=C "$@" >/dev/null 2>"$work/diagnostic"; then
                printf 'OK\n'
            else
                code=unknown
                while IFS= read -r line; do
                    case $line in
                        *'REMOTE HOST IDENTIFICATION HAS CHANGED'*|*'Host key verification failed'*) code=fingerprint; break ;;
                        *'Could not resolve hostname'*|*'Name or service not known'*) code=dns; break ;;
                        *'Connection timed out'*|*'Operation timed out'*|*'Connection timeout'*|*'timed out during'*) code=timeout; break ;;
                        *'Connection refused'*) code=refused; break ;;
                        *'No route to host'*|*'Network is unreachable'*) code=network; break ;;
                        *'Too many authentication failures'*) code=attempts; break ;;
                        *'Permission denied'*|*'Authentication failed'*) code=authentication ;;
                        *'muxserver_listen'*|*'ControlSocket'*) code=mux ;;
                        *'ssh_askpass:'*) code=ask; break ;;
                    esac
                done <"$work/diagnostic"
                printf 'FAIL %s\n' "$code"
            fi
        ) </dev/null >"$work/request" &
        worker=$!
        exec 4<"$work/request"
        authenticated=no
        failure=unknown
        while IFS= read -r event <&4; do
            case $event in
                'ASK '*)
                    printf '\n%s %s\n' "$token" "$event"
                    IFS= read -r kd_reply || exit 255
                    case $kd_reply in
                        +*) printf '%s\n' "$kd_reply" >&3; unset kd_reply ;;
                        *) exit 255 ;;
                    esac ;;
                OK) authenticated=yes; break ;;
                'FAIL '*) failure=${event#FAIL }; break ;;
                *) break ;;
            esac
        done
        wait "$worker" || authenticated=no
        worker=
        exec 3>&- 4<&-
        if [ "$authenticated" != yes ]; then error "NODE $failure"; fi
        printf '\n%s OPEN\n' "$token"
        set -- "$@" -oControlMaster=no -oProxyCommand=false -oBatchMode=yes
        ssh "$@" -O check -- "$host" </dev/null >/dev/null 2>&1 || error '网关不支持 SSH 连接复用或连接已中断'
        if [ -n "$saved" ]; then
            stty "$saved" || error '网关无法恢复终端状态'
            saved=
        fi
        printf '\n%s READY\n' "$token"
        if [ "$kind" = tty ]; then
            set -- "$@" -tt -e none -- "$host"
            if [ -n "$command" ]; then set -- "$@" "$command"; fi
            # Keep the interactive SSH mux client on the foreground tty so
            # window-change signals reach the node after login.
            if ssh "$@"; then exit 0; else exit "$?"; fi
        fi
        if [ "$kind" = index ]; then
            # Forward the non-interactive command through SSH to the file
            # node. Never interpret the program on the login host.
            set -- "$@" -T -- "$host" "$command"
        else
            set -- "$@" -T -s -- "$host" sftp
        fi
        exec 5<&0
        ssh "$@" <&5 5<&- &
        session=$!
        exec 5<&-
        if wait "$session"; then code=0; else code=$?; fi
        session=
        exit "$code"
        """#
}
