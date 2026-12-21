# Shared pure check-run reduction for required-head verification and routing.
# Sourcing has no side effects. Inputs are JSON arrays: normalized check runs
# (name/status/conclusion/suite/started_at) and suite-to-workflow mappings.
# Every workflow must be green; any in-flight run retains pending precedence.
#
# A run that carries `external_id` and `app_slug` is also split by LINEAGE: a
# Checks-API publication (app `github-actions`, empty external_id; the
# discriminator of scripts/gate-api-lineage-blocking.sh and gate (a), #1215)
# lands in the head's FIRST check suite, which can map to the same workflow as
# a later job-native run. GitHub reads both lineages and a red Checks-API run
# blocks on its own (#841), so grouping them together would let a native
# success mask the published failure (wave audit of 04d0c824). A run without
# those fields groups by workflow alone, as before.
head_check_runs_reduce() {  # <check name> <runs.json> <workflows.json>
  [ "$#" -eq 3 ] && [ -r "$2" ] && [ -r "$3" ] || return 2
  jq -n --arg n "$1" --slurpfile r "$2" --slurpfile m "$3" '
    ($m[0] | map({key: (.suite|tostring), value: (.wf|tostring)}) | from_entries) as $bysuite
    | [ $r[0][] | select(.name == $n)
        | . + {wf: (($bysuite[(.suite|tostring)] // ("suite:" + (.suite|tostring)))
                   + (if has("external_id") and (.app_slug // "") == "github-actions"
                         and (.external_id // "") == ""
                      then ":checks-api" else "" end))} ]
    | if length == 0 then {state:"absent", conclusion:"absent"}
      else
        group_by(.wf)
        | map(if any(.status != "completed") then {state:"pending", conclusion:"pending"}
              else (sort_by(.started_at // "") | last
                    | {state: (if (.conclusion == "success" or .conclusion == "neutral" or .conclusion == "skipped")
                               then "green" else "failed" end),
                       conclusion: (.conclusion // "pending")})
              end)
        | {state: (if any(.state == "pending") then "pending"
                   elif all(.state == "green") then "green" else "failed" end),
           # Merge-clearance routing requires an actual success, even when
           # neutral/skipped are acceptable for a required build check.
           conclusion: (if any(.state == "pending") then "pending"
                        elif all(.conclusion == "success") then "success"
                        elif length == 1 then .[0].conclusion else "failure" end)}
      end'
}
