# shellcheck shell=bash
# scripts/lib/armed-base-marker-envelope.sh
#
# Canonical envelope constants and decoder for armed-base-freshness markers.
# Consumers remain responsible for their own repository, PR, identity, kind,
# generation, ordering, and payload-field validation. Keeping those policy
# decisions outside this library lets the merge-group authorization boundary
# apply a stricter, independent lineage interpretation while sharing only the
# byte-level comment-envelope contract with the marker producer.

MERGEPATH_ARMED_BASE_MARKER_SCHEMA="mergepath-armed-base-freshness/v1"
MERGEPATH_ARMED_BASE_MARKER_RE='<!-- mergepath-armed-base-freshness:v1 (?<payload>[A-Za-z0-9+/=]+) -->'
readonly MERGEPATH_ARMED_BASE_MARKER_SCHEMA MERGEPATH_ARMED_BASE_MARKER_RE

# mergepath_armed_base_marker_decode_comments COMMENTS_JSON
#
# rc 0: stdout is a comment-id-sorted JSON array of schema-matching decoded
#       payload objects with authoritative comment metadata attached.
# rc 1: the input or decoded result could not satisfy the JSON contract.
#
# Malformed and foreign-schema envelopes are ignored. Payload-supplied
# metadata cannot spoof GitHub metadata because the authoritative fields are
# added on the right-hand side of the object merge.
mergepath_armed_base_marker_decode_comments() {
  [ "$#" -eq 1 ] || return 1
  printf '%s' "$1" | jq -ce \
    --arg schema "$MERGEPATH_ARMED_BASE_MARKER_SCHEMA" \
    --arg marker_re "$MERGEPATH_ARMED_BASE_MARKER_RE" '
      select(type == "array") |
      [ .[] as $comment |
        select($comment | type == "object") |
        try (
          (($comment.body // "") | capture($marker_re).payload | @base64d | fromjson)
          + {
              _comment_id: $comment.id,
              _comment_url: ($comment.html_url // ""),
              _comment_created_at: ($comment.created_at // ""),
              _comment_author: ($comment.user.login // "")
            }
        ) catch empty |
        select(type == "object" and .schema == $schema)
      ] | sort_by(._comment_id)
    '
}
