#!/bin/bash
# Sourced by tools/setup.sh and tools/play.sh: are the external drives the game and setup's outputs live on connected?
# Defines functions only.
#
# setup_volume_of PATH       /Volumes/NAME for a path on another drive; nothing for a path on this Mac's own disk
# setup_volume_mounted VOL   true when VOL (/Volumes/NAME) is a mounted volume, not just a folder of that name
# setup_check_drives WHAT=PATH ...   prints which drives are not connected, with what to do, and returns 1; returns 0
#                            when every path is on this Mac or on a connected drive. A path that is a link (build/
#                            after setup --data) is checked at the link's target too.
#
# Why: setup and play keep paths such as /Volumes/GameSSD/... in build/setup/config.sh. With the drive unplugged,
# writing there creates an ordinary folder /Volumes/GameSSD on the Mac's own disk; macOS then mounts the drive as
# "GameSSD 1" and every saved path points at the wrong place.

setup_volume_of() {
    case "$1" in
        /Volumes/?*)
            local rest="${1#/Volumes/}"
            echo "/Volumes/${rest%%/*}"
            ;;
    esac
}

setup_mounts() { { command -v mount >/dev/null 2>&1 && mount || /sbin/mount; } 2>/dev/null; }

setup_volume_mounted() { setup_mounts | grep -qF " on $1 ("; }

setup_check_drives() {
    local item what path p vol alt bad="" seen=" "
    for item in "$@"; do
        what="${item%%=*}"
        path="${item#*=}"
        [ -n "$path" ] || continue
        for p in "$path" "$( [ -L "$path" ] && readlink "$path")"; do
            [ -n "$p" ] || continue
            vol="$(setup_volume_of "$p")"
            [ -n "$vol" ] || continue
            case "$seen" in *" $vol "*) continue ;; esac
            seen="$seen$vol "
            setup_volume_mounted "$vol" && continue
            bad="$bad  - $what is on the drive \"${vol#/Volumes/}\" ($p), which is not connected\n"
            # Mounted under another name ("GameSSD 1") because a folder of its name was left in /Volumes?
            alt="$(setup_mounts | sed -n "s|.* on \\($vol [0-9][0-9]*\\) (.*|\\1|p" | head -1)"
            [ -n "$alt" ] && bad="$bad    macOS mounted it as \"${alt#/Volumes/}\" instead: eject it and plug it in again (restart the Mac if that keeps happening)\n"
        done
    done
    [ -z "$bad" ] && return 0
    printf '%s\n' "a drive this needs is not connected:" >&2
    printf '%b' "$bad" >&2
    printf '%s\n' "  Plug it in (it must keep the same name; check with: ls /Volumes), then run this again." >&2
    return 1
}
