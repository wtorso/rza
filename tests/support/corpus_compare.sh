#!/usr/bin/env bash
set -uo pipefail

if [ "$#" -ne 5 ]; then
    echo "usage: corpus_compare.sh BASE_SOURCE_DIR BASE_COMPILER" >&2
    echo "  CURRENT_SOURCE_DIR CURRENT_COMPILER WORK_DIR" >&2
    exit 2
fi

base_source_dir=$1
base_compiler=$2
current_source_dir=$3
current_compiler=$4
work_dir=$5

if [ ! -d "$base_source_dir" ] || [ ! -d "$current_source_dir" ]; then
    echo "FATAL: source directories must exist" >&2
    exit 2
fi
if [ ! -x "$base_compiler" ] || [ ! -x "$current_compiler" ]; then
    echo "FATAL: compiler paths must be executable" >&2
    exit 2
fi
if [ -e "$work_dir" ]; then
    echo "FATAL: work directory already exists: $work_dir" >&2
    exit 2
fi
mkdir --parents "$work_dir" || exit 2
manifest=$work_dir/tracked-rza
if ! git -C "$base_source_dir" ls-files -z -- '*.rza' >"$manifest"; then
    echo "FATAL: cannot enumerate tracked baseline sources" >&2
    exit 2
fi
if [ ! -s "$manifest" ]; then
    echo "FATAL: empty baseline corpus" >&2
    exit 1
fi

compare_source() {
    local mode=$1 source=$2 index=$3
    local base=$work_dir/$mode/base-$index
    local current=$work_dir/$mode/current-$index
    local input=$base_source_dir/$source
    "$base_compiler" "$input" "--$mode" -o "$base.c" \
        >"$base.out" 2>"$base.err"
    local base_status=$?
    "$current_compiler" "$input" "--$mode" -o "$current.c" \
        >"$current.out" 2>"$current.err"
    local current_status=$?
    printf '%s\t%s\t%d\n' "$mode" "$source" "$base_status" \
        >>"$work_dir/$mode/base-status.tsv"
    printf '%s\t%s\t%d\n' "$mode" "$source" "$current_status" \
        >>"$work_dir/$mode/current-status.tsv"
    if [ "$base_status" -gt 1 ] || [ "$current_status" -gt 1 ]; then
        tool_errors=$((tool_errors + 1))
        printf 'TOOL_ERROR %s %s base=%d current=%d\n' \
            "$mode" "$source" "$base_status" "$current_status" >&2
        return
    fi
    if [ "$base_status" -eq 0 ]; then
        accepted=$((accepted + 1))
    else
        rejected=$((rejected + 1))
    fi
    local output_error=0
    if [ "$base_status" -eq 0 ] && [ ! -f "$base.c" ]; then output_error=1; fi
    if [ "$current_status" -eq 0 ] && [ ! -f "$current.c" ]; then output_error=1; fi
    if [ "$output_error" -ne 0 ]; then
        tool_errors=$((tool_errors + 1))
        printf 'TOOL_ERROR %s %s accepted without C output\n' \
            "$mode" "$source" >&2
    fi
    if [ "$base_status" -ne "$current_status" ]; then
        status_mismatches=$((status_mismatches + 1))
        printf 'STATUS_MISMATCH %s %s base=%d current=%d\n' \
            "$mode" "$source" "$base_status" "$current_status" >&2
        return
    fi
    if [ "$base_status" -ne 0 ] || [ "$output_error" -ne 0 ]; then return; fi
    cmp --silent "$base.c" "$current.c"
    local cmp_status=$?
    if [ "$cmp_status" -eq 0 ]; then
        identical=$((identical + 1))
        return
    fi
    if [ "$cmp_status" -ne 1 ]; then
        tool_errors=$((tool_errors + 1))
        printf 'TOOL_ERROR %s %s cmp exit=%d\n' "$mode" "$source" "$cmp_status" >&2
        return
    fi
    byte_mismatches=$((byte_mismatches + 1))
    printf 'BYTE_MISMATCH %s %s\n' "$mode" "$source" >&2
}

compare_mode() {
    local mode=$1 source index=0
    mkdir --parents "$work_dir/$mode" || return 2
    rows=0
    accepted=0
    rejected=0
    identical=0
    status_mismatches=0
    byte_mismatches=0
    tool_errors=0
    while IFS= read -r -d '' source; do
        index=$((index + 1))
        rows=$index
        compare_source "$mode" "$source" "$index"
    done <"$manifest"
    local summary_format='%s rows=%d accepted=%d rejected=%d identical=%d '
    summary_format+='status_mismatches=%d byte_mismatches=%d tool_errors=%d\n'
    printf "$summary_format" "$mode" "$rows" "$accepted" "$rejected" "$identical" \
        "$status_mismatches" "$byte_mismatches" "$tool_errors" |
        tee "$work_dir/$mode.summary"
}

total_rows=0
total_accepted=0
total_rejected=0
total_identical=0
total_status_mismatches=0
total_byte_mismatches=0
total_tool_errors=0
for mode in emit-c emit-lib; do
    compare_mode "$mode" || exit 2
    total_rows=$((total_rows + rows))
    total_accepted=$((total_accepted + accepted))
    total_rejected=$((total_rejected + rejected))
    total_identical=$((total_identical + identical))
    total_status_mismatches=$((total_status_mismatches + status_mismatches))
    total_byte_mismatches=$((total_byte_mismatches + byte_mismatches))
    total_tool_errors=$((total_tool_errors + tool_errors))
done
all_format='all rows=%d accepted=%d rejected=%d identical=%d '
all_format+='status_mismatches=%d byte_mismatches=%d tool_errors=%d\n'
printf "$all_format" "$total_rows" "$total_accepted" "$total_rejected" \
    "$total_identical" "$total_status_mismatches" "$total_byte_mismatches" \
    "$total_tool_errors" | tee "$work_dir/all.summary"
if [ "$total_status_mismatches" -ne 0 ] || [ "$total_byte_mismatches" -ne 0 ] ||
        [ "$total_tool_errors" -ne 0 ]; then
    exit 1
fi
