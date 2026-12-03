#!/bin/bash

# On the Mac, use the same native OpenSSH configuration for reads, probes and Terminal login.
if [[ $1 == ssh ]]; then
    destination=$2
    operation=$3
    export LC_ALL=C
    config=$(/usr/bin/ssh -GT -- "$destination" </dev/null) || exit 255
    control_path=
    control_persist=
    while IFS=' ' read -r key value; do
        case $key in
            controlpath) control_path=$value ;;
            controlpersist) control_persist=$value ;;
        esac
    done <<< "$config"

    options=(-o ControlMaster=auto)
    if [[ -z $control_path || $control_path == none ]]; then
        directory=/tmp/.slurm-monitor-$UID
        if [[ ! -e $directory && ! -L $directory ]]; then
            /bin/mkdir -m 700 "$directory" 2>/dev/null || :
        fi
        if [[ ! -d $directory || -L $directory || ! -O $directory ||
              $(/usr/bin/stat -f '%Lp' "$directory") != 700 ]]; then
            printf 'SSH control socket directory is not private: %s (expected owner-only permissions).\n' "$directory" >&2
            exit 1
        fi
        options+=(-o "ControlPath=$directory/%C")
    fi
    if [[ -z $control_persist || $control_persist == no ]]; then
        options+=(-o ControlPersist=10m)
    fi
    options+=(-o ConnectionAttempts=1 -o ConnectTimeout=12 -o ClearAllForwardings=yes
              -o ForwardAgent=no -o PermitLocalCommand=no -o RemoteCommand=none)
    case $operation in
        login)
            if /usr/bin/ssh "${options[@]}" -O check -- "$destination" >/dev/null 2>&1; then exit 0; fi
            exec /usr/bin/ssh "${options[@]}" -o BatchMode=no -fN -- "$destination"
            ;;
        check)
            exec /usr/bin/ssh "${options[@]}" -o BatchMode=yes -O check -- "$destination"
            ;;
        read)
            exec /usr/bin/ssh "${options[@]}" -o BatchMode=yes -o ServerAliveInterval=15 \
                -o ServerAliveCountMax=2 -o StdinNull=no -o SessionType=default -T -- "$destination" "$4"
            ;;
    esac
    exit 2
fi

set -o pipefail
export LC_ALL=C SLURM_TIME_FORMAT=standard

frame() {
    printf '@@SLURM_MONITOR %s\n' "$1"
}

emit() {
    frame "$1"
    if [[ -n $2 ]]; then printf '%s\n' "$2"; fi
}

fail() {
    printf 'Slurm Monitor: %s\n' "$*" >&2
    exit 1
}

require_commands() {
    local tool missing=()
    for tool; do
        if ! command -v "$tool" >/dev/null; then missing+=("$tool"); fi
    done
    if ((${#missing[@]})); then
        fail "Missing cluster commands: ${missing[*]}. Make them available on PATH for noninteractive SSH sessions."
    fi
}

read_associations() {
    sacctmgr -n -P show assoc "user=$monitored" format=Account,User,GrpTRES,MaxTRES,GrpJobs,MaxJobs,MaxSubmit
}

add_path() {
    local previous
    for previous in "${paths[@]}"; do
        [[ $previous != "$1" ]] || return 0
    done
    paths+=("$1")
}

add_existing_path() {
    if [[ -d $1 ]]; then add_path "$1"; fi
}

collect_paths() {
    local group
    paths=()
    if [[ $monitored != */* && $monitored != . && $monitored != .. ]]; then
        add_existing_path "/work/$monitored"
        while IFS='|' read -r group _; do
            if [[ -n $group && $group != */* && $group != . && $group != .. ]]; then
                add_existing_path "/hpc/group/$group/users/$monitored"
            fi
        done <<< "$associations"
    fi
    for group; do add_existing_path "$group"; done
}

join_ids() {
    local IFS=,
    printf '%s' "$*"
}

mode=$1
monitored=$2
account=$3
shift 3

if [[ $mode == logs ]]; then
    require_commands sacct tail
    id=$1
    [[ $id =~ ^[0-9]+([_+][0-9]+)?$ ]] || fail 'This job has no individual Slurm job ID.'
    if [[ -z $monitored ]]; then monitored=$(whoami) || fail 'Could not identify the SSH user.'; fi
    record=$(sacct -X -n -P --expand-patterns -j "$id" \
        -o JobID%64,User%64,Account%64,StdOut%4096,StdErr%4096 2>/dev/null) ||
        record=$(sacct -X -n -P -j "$id" -o JobID%64,User%64,Account%64,StdOut%4096,StdErr%4096 2>/dev/null) ||
        fail 'Slurm accounting on this host cannot resolve job log files.'
    out= err= matched=
    while IFS='|' read -r job owner job_account stdout stderr; do
        if [[ $job == "$id" && $owner == "$monitored" && ( -z $account || $job_account == "$account" ) ]]; then
            out=$stdout err=$stderr matched=yes
        fi
    done <<< "$record"
    [[ -n $matched ]] || fail 'No accounting record for this job and account.'
    show_log() {
        local label=$1 path=$2
        if [[ $path != /* ]]; then
            printf '=== %s ===\nNo absolute log path reported by Slurm.\n' "$label"
        else
            printf '=== %s · %s ===\n' "$label" "$path"
            if [[ ! -f $path || ! -r $path ]]; then
                printf 'Log is not readable on this login host.\n'
            elif [[ ! -s $path ]]; then
                printf 'The log file is empty.\n'
            elif ! tail -c 32768 -- "$path"; then
                printf '\nCould not read the log on this login host.\n'
            fi
        fi
    }
    if [[ -n $out && ( $out == "$err" || -z $err ) ]]; then
        show_log 'stdout (may include stderr)' "$out"
    else
        show_log stdout "$out"
        printf '\n'
        show_log stderr "$err"
    fi
    exit 0
fi

if [[ $mode == storage ]]; then
    if (($#)); then
        paths=()
        for path; do add_path "$path"; done
    else
        if [[ -z $monitored ]]; then monitored=$(whoami) || fail 'Could not identify the SSH user.'; fi
        if [[ -n $account ]]; then
            associations=$account
        else
            require_commands sacctmgr
            associations=$(read_associations) || fail 'sacctmgr could not read storage path defaults.'
        fi
        collect_paths
    fi

    frame storage
    if ((${#paths[@]} == 0)); then exit 0; fi
    require_commands du
    limit=timeout
    if ! command -v "$limit" >/dev/null; then
        limit=gtimeout
        require_commands "$limit"
    fi
    errors=()
    # User/group quota is filesystem-wide, not usage attributable to an arbitrary path.
    for path in "${paths[@]}"; do
        if [[ ! -d $path ]]; then
            errors+=("$path: directory does not exist or cannot be accessed.")
            continue
        fi
        if result=$("$limit" -k 10s 1200s du -skH -- "$path"); then
            IFS=$'\t ' read -r blocks _ <<< "$result"
            if [[ $blocks =~ ^[0-9]+$ ]]; then
                printf '%s\t%s\n' "$((10#$blocks * 1024))" "$path"
            else
                errors+=("$path: du returned an unreadable size.")
            fi
        else
            status=$?
            if ((status == 124 || status == 137)); then
                errors+=("$path: storage measurement timed out.")
            else
                errors+=("$path: du failed (exit $status); check directory access.")
            fi
        fi
    done
    if ((${#errors[@]})); then
        frame storage-error
        printf '%s\n' "${errors[@]}"
    fi
    exit 0
fi

[[ $mode == report ]] || fail "Unknown read operation: $mode."
require_commands sacctmgr squeue sacct sstat
login=$(whoami) || fail 'Could not identify the SSH user.'
monitored=${monitored:-$login}
emit whoami "$monitored"
if clock=$(date '+%s|%Y-%m-%dT%H:%M:%S' 2>/dev/null); then emit clock "$clock"; fi

associations=$(read_associations) || fail 'sacctmgr could not read Slurm associations.'
emit associations "$associations"
# Use one controller reply. A job that starts between two queries could otherwise
# be absent from both the running and pending lists.
queue=$(squeue -h --array -u "$monitored" -t R,PD -o '%i|%j|%T|%C|%m|%M|%P|%N|%a|%D|%r|%S') || fail 'squeue could not read the job queue.'
running=$(awk -F '|' 'BEGIN { OFS="|" } $3=="RUNNING" {print $1,$2,$3,$4,$5,$6,$7,$8,$9,$10}' <<< "$queue")
emit running "$running"
pending=$(awk -F '|' 'BEGIN { OFS="|" } $3=="PENDING" {print $1,$2,$4,$5,$11,$12,$9,$10}' <<< "$queue")
emit pending "$pending"

ids=()
while IFS='|' read -r id _; do
    if [[ $id =~ ^[0-9]+([_+][0-9]+)?$ ]]; then ids+=("$id"); fi
done <<< "$running"
if ((${#ids[@]} > 1)); then
    # JobArrayID is squeue's %i (e.g. 42_2 or 44+1); JobID is the raw %A.
    # Keep this optional lookup separate from the authoritative R,PD snapshot.
    if submissions=$(squeue -h --array -u "$monitored" -t R \
        -O 'JobArrayID:0|,AllocNodes:0|,AllocSID:0|,BatchHost:0|,SubmitTime:0|,StartTime:0|,WorkDir:0' 2>/dev/null); then
        emit submissions "$submissions"
    fi
fi
frame usage
if ((${#ids[@]})); then
    if usage=$(sstat -n -P -a -j "$(join_ids "${ids[@]}")" -o JobID,MaxRSS,AveCPU,MaxDiskWrite 2>&1); then
        while IFS= read -r line; do
            if [[ $line == *'|'*'|'* ]]; then printf '%s\n' "$line"; fi
        done <<< "$usage"
    elif [[ $usage != *'no steps running'* && $usage != *'Invalid job id specified'* ]]; then
        fail "sstat could not read running job usage: $usage"
    fi
fi
frame failures
sacct -X -n -P -u "$monitored" -S now-24hours \
    -o JobID,JobName%60,State%32,ExitCode,Start,End,Elapsed,MaxRSS,ReqMem,Account || fail 'sacct could not read recent jobs.'

scron=
if command -v scrontab >/dev/null; then
    cron_user=()
    if [[ $monitored != "$login" ]]; then cron_user=(-u "$monitored"); fi
    scron=$(scrontab -l "${cron_user[@]}" 2>/dev/null) || scron=
fi
emit scrontab "$scron"
frame crontab
if command -v crontab >/dev/null; then
    cron_user=()
    if [[ $monitored != "$login" ]]; then cron_user=(-u "$monitored"); fi
    if cron=$(crontab "${cron_user[@]}" -l 2>&1); then
        if [[ -n $cron ]]; then printf '%s\n' "$cron"; fi
    elif [[ $cron != *'no crontab for '* ]]; then
        emit cron-unavailable 'crontab: not available on this host'
    fi
else
    emit cron-unavailable 'crontab: not available on this host'
fi

frame cron-jobs
ids=()
if [[ -n $scron ]]; then
    while IFS='|' read -r id name cpus memory reason rest; do
        if [[ $id =~ ^[0-9]+$ && ( $reason == BeginTime || $reason == '(BeginTime)' ) ]]; then
            require_commands scontrol
            if job=$(scontrol -o show job "$id" 2>&1); then
                printf '%s\n' "$job"
                ids+=("$id")
            elif [[ $job != *'Invalid job id specified'* ]]; then
                fail "scontrol could not inspect pending job $id: $job"
            fi
        fi
    done <<< "$pending"
fi
if ((${#ids[@]})); then
    history_command=(sacct -D -X -n -P -j "$(join_ids "${ids[@]}")" -o JobIDRaw,State%32,ExitCode,End)
    if command -v timeout >/dev/null; then history_command=(timeout -k 2s 8s "${history_command[@]}"); fi
    if history=$("${history_command[@]}" 2>/dev/null); then
        printf '%s\n' "$history" | sort -t '|' -k1,1 -k4,4r | awk -F '|' '
            $1 ~ /^[0-9]+$/ && $4 ~ /^[0-9][0-9][0-9][0-9]-/ && count[$1]++ < 3 {
                if ($1 != current) { print "@@SLURM_MONITOR history " $1; current = $1 }
                print $2 "|" $3 "|" $4
            }'
    fi
fi

collect_paths "$@"
frame paths
if ((${#paths[@]})); then printf '%s\n' "${paths[@]}"; fi
