# Use the wireless backport version only for guards controlling wireless APIs.
# Timer, VFS, procfs and other core-kernel guards retain LINUX_VERSION_CODE.
function wireless(text) {
    return text ~ /(cfg80211|nl80211|wiphy|wireless_dev|ieee80211|IEEE80211_|NL80211_|wdev->|mgmt->|link_id|radio_idx)/
}
{
    lines[NR]=$0
    if ($0 ~ /^[[:space:]]*#[[:space:]]*if(n?def)?([[:space:]]|\()/) {
        depth++
        start[depth]=NR
    }
    if ($0 ~ /^[[:space:]]*#[[:space:]]*endif/) {
        first=start[depth]
        # Nested wireless branches also determine their enclosing API guard.
        text=""
        for (i=first+1; i<NR; i++) text=text "\n" lines[i]
        # Key callback changes may be backported before their upstream release.
        # Only inspect the direct positive branch, so enclosing guards and
        # unrelated wireless changes retain their existing version predicates.
        key_text=""; nested=0
        for (i=first+1; i<NR; i++) {
            if (!nested && lines[i] ~ /^[[:space:]]*#[[:space:]]*(else|elif)/) break
            if (lines[i] ~ /^[[:space:]]*#[[:space:]]*if(n?def)?([[:space:]]|\()/) nested++
            if (!nested) key_text=key_text "\n" lines[i]
            if (lines[i] ~ /^[[:space:]]*#[[:space:]]*endif/) nested--
        }
        if (lines[first] ~ /^[[:space:]]*#[[:space:]]*if[[:space:]]+(LINUX_VERSION_CODE|CFG80211_VERSION)[[:space:]]*>=[[:space:]]*KERNEL_VERSION\([0-9,[:space:]]+\)[[:space:]]*$/ &&
            key_text ~ /enum[[:space:]]+nl80211_key_type|key_type[[:space:]]*==[[:space:]]*NL80211_KEYTYPE_PAIRWISE|NL80211_KEYTYPE_GROUP/) {
            lines[first]="#if REXWRT_CFG80211_KEY_TYPE"
        }
        # Optional call and callback arguments may contain no wireless names.
        # Inspect their unfinished prefix across sibling argument guards,
        # stopping at a completed statement or block so a preceding wireless
        # call cannot classify an unrelated timer/VFS guard.
        signature=""
        for (i=first-1; i>0; i--) {
            if (lines[i] ~ /^[[:space:]]*#/) continue
            if (lines[i] ~ /[{};]/) break
            signature=lines[i] "\n" signature
        }
        if (wireless(text) || wireless(signature)) {
            gsub(/LINUX_VERSION_CODE/, "CFG80211_VERSION", lines[first])
            nested=0
            for (i=first+1; i<NR; i++) {
                if (lines[i] ~ /^[[:space:]]*#[[:space:]]*if(n?def)?([[:space:]]|\()/) nested++
                if (!nested && lines[i] ~ /^[[:space:]]*#[[:space:]]*elif/) gsub(/LINUX_VERSION_CODE/, "CFG80211_VERSION", lines[i])
                if (lines[i] ~ /^[[:space:]]*#[[:space:]]*endif/) nested--
            }
        }
        depth--
        if (depth<0) exit 1
    }
}
END {
    if (depth) exit 1
    print "/* OpenWrt supplies cfg80211 independently of the target kernel. */"
    print "#include <linux/version.h>"
    print "#ifndef CFG80211_VERSION"
    print "#define CFG80211_VERSION LINUX_VERSION_CODE"
    print "#endif"
    for (i=1; i<=NR; i++) print lines[i]
}
