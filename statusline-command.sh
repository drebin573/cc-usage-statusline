#!/bin/sh
# Claude Code status line — two-line layout
# Line 1: cwd (left) ··· context/5hr/7day progress bars (right)
# Line 2: repo hyperlink + branch (left) ··· session cost (right)
#
# ─────────────────────────────────────────────────────────────────────────────
# INSTALL (for a human or an agent — these steps are self-contained):
#
#   1. Copy this file to ~/.claude/statusline-command.sh and make it executable:
#        mkdir -p ~/.claude
#        cp statusline-command.sh ~/.claude/statusline-command.sh
#        chmod +x ~/.claude/statusline-command.sh
#
#   2. Point Claude Code at it by adding this to ~/.claude/settings.json.
#      MERGE this key into the existing JSON — do not overwrite the file:
#        "statusLine": {
#          "type": "command",
#          "command": "<ABSOLUTE-PATH-TO-HOME>/.claude/statusline-command.sh"
#        }
#      (use the absolute path, e.g. /Users/you/.claude/statusline-command.sh)
#
#   3. Requirements: `jq` and `git` must be on PATH. Claude Code v2.1.153+
#      recommended (provides accurate $COLUMNS for right-alignment).
#
#   4. Start a new Claude Code session (or run /statusline) to see it.
#
# See README.md in this directory for the full guide.
# ─────────────────────────────────────────────────────────────────────────────

input=$(cat)

# ── data extraction ──────────────────────────────────────────
cwd=$(echo "$input" | jq -r '.workspace.current_dir // .cwd // ""')
used=$(echo "$input" | jq -r '.context_window.used_percentage // empty')
rate_5h=$(echo "$input" | jq -r '.rate_limits.five_hour.used_percentage // empty')
rate_7d=$(echo "$input" | jq -r '.rate_limits.seven_day.used_percentage // empty')
reset_5h=$(echo "$input" | jq -r '.rate_limits.five_hour.resets_at // empty')
cost=$(echo "$input" | jq -r '.cost.total_cost_usd // empty')
# Tokens currently in context = the last request's input (fresh + cache write
# + cache read). Same figure the context bar's used_percentage is based on;
# empty before the session's first response, like the bar.
ctx_tokens=$(echo "$input" | jq -r '
  .context_window.current_usage // empty
  | (.input_tokens // 0) + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0)')
ctx_size=$(echo "$input" | jq -r '.context_window.context_window_size // empty')

# ── clear threshold (configurable) ───────────────────────────
# The point where the context bar (and the token count under it) turns from
# cyan to yellow → orange → red, telling you to /clear or /compact before
# context rot sets in. Set these as environment variables (e.g. in the "env"
# block of ~/.claude/settings.json) or by putting a value after the ":-" on
# the lines below:
#
#   STATUSLINE_CLEAR_PCT     percent of the context window      e.g. 50
#   STATUSLINE_CLEAR_TOKENS  tokens in context (k / M allowed)  e.g. 300k
#   STATUSLINE_CLEAR_MODELS  per-model overrides, comma-separated
#                            name=value pairs                   e.g. sonnet=120k,haiku=60%
#
# PCT and TOKENS: set either or both; whichever is reached first wins.
# MODELS: each name is matched (case-insensitively) against the model's id
# and display name, e.g. "opus", "sonnet", "claude-haiku-5-5". The first
# match replaces PCT/TOKENS for that model. A value ending in % is a percent;
# anything else is a token count.
# Fallback: a token threshold at or beyond the model's window can never fire,
# so it's ignored there and the percent threshold applies instead. With no
# usable threshold at all, 50%.
clear_pct_raw="${STATUSLINE_CLEAR_PCT:-}"
clear_tokens_raw="${STATUSLINE_CLEAR_TOKENS:-}"
clear_models_raw="${STATUSLINE_CLEAR_MODELS:-}"

# Per-model override: first name=value pair whose name appears in the model
# id or display name
model_id=$(echo "$input" | jq -r '.model.id // empty')
model_name=$(echo "$input" | jq -r '.model.display_name // empty')
if [ -n "$clear_models_raw" ]; then
  model_val=$(printf '%s' "$clear_models_raw" | awk -v id="$model_id" -v nm="$model_name" '{
    id = tolower(id); nm = tolower(nm)
    n = split($0, pairs, ",")
    for (i = 1; i <= n; i++) {
      eq = index(pairs[i], "="); if (!eq) continue
      k = tolower(substr(pairs[i], 1, eq - 1)); v = substr(pairs[i], eq + 1)
      gsub(/^[ \t]+|[ \t]+$/, "", k); gsub(/[ \t]/, "", v)
      if (k != "" && v != "" && (index(id, k) || index(nm, k))) { print v; exit }
    }
  }')
  if [ -n "$model_val" ]; then
    case "$model_val" in
      *%) clear_pct_raw="$model_val"; clear_tokens_raw="" ;;
      *)  clear_tokens_raw="$model_val"; clear_pct_raw="" ;;
    esac
  fi
fi

# "300k" / "1.2M" / "300,000" → integer tokens; empty if unparseable
clear_tokens=$(printf '%s' "$clear_tokens_raw" | awk '{
  s = tolower($0); gsub(/[ ,_]/, "", s); m = 1
  if (s ~ /k$/) { m = 1000; sub(/k$/, "", s) }
  else if (s ~ /m$/) { m = 1000000; sub(/m$/, "", s) }
  if (s ~ /^[0-9]+(\.[0-9]+)?$/ && s * m > 0) printf "%d", s * m }')
# "50" / "50%" / "62.5" → integer permille (0–1000); empty if unparseable
clear_pm=$(printf '%s' "$clear_pct_raw" | awk '{
  s = $0; gsub(/[ %]/, "", s)
  if (s !~ /^[0-9]+(\.[0-9]+)?$/) exit
  s += 0   # force numeric: after gsub, awk would compare "60" <= 100 as strings
  if (s > 0 && s <= 100) printf "%d", s * 10 }')
# A token threshold that doesn't fit in this model's window never fires —
# drop it so the percent threshold (or the 50% default) takes over
if [ -n "$clear_tokens" ] && [ -n "$ctx_size" ] && [ "$ctx_size" -gt 0 ] 2>/dev/null \
   && [ "$clear_tokens" -ge "$ctx_size" ]; then
  clear_tokens=""
fi
[ -z "$clear_pm" ] && [ -z "$clear_tokens" ] && clear_pm=500

# Where the threshold sits on the bar, in permille of the context window:
# the earlier of the percent and token thresholds.
thresh_pm=1000
[ -n "$clear_pm" ] && thresh_pm=$clear_pm
if [ -n "$clear_tokens" ] && [ -n "$ctx_size" ] && [ "$ctx_size" -gt 0 ] 2>/dev/null; then
  tok_pm=$(( clear_tokens * 1000 / ctx_size ))
  [ "$tok_pm" -lt "$thresh_pm" ] && thresh_pm=$tok_pm
fi

# Fill level in permille (from used_percentage, same figure the bar draws)
used_pm=""
[ -n "$used" ] && used_pm=$(awk -v p="$used" 'BEGIN{ v = int(p * 10 + 0.5); if (v < 0) v = 0; if (v > 1000) v = 1000; print v }')

# Past the threshold? Compare against the raw numbers, not the bar position,
# so a token threshold fires on the exact token count.
past_clear=0
[ -n "$clear_pm" ] && [ -n "$used_pm" ] && [ "$used_pm" -ge "$clear_pm" ] && past_clear=1
[ -n "$clear_tokens" ] && [ -n "$ctx_tokens" ] && [ "$ctx_tokens" -ge "$clear_tokens" ] && past_clear=1
# Token threshold set but window size unknown: can't place it on the bar, so
# once it fires, color the whole fill.
[ "$past_clear" -eq 1 ] && [ -n "$used_pm" ] && [ "$used_pm" -lt "$thresh_pm" ] && thresh_pm=0

# Escalate yellow → orange → red across the span from threshold to full:
# orange halfway there, red 80% of the way (a 50% threshold gives 50/75/90).
ctx_normal_color="\033[38;5;73m"   # muted cyan
ctx_warn_color="$ctx_normal_color"
if [ "$past_clear" -eq 1 ]; then
  span=$(( 1000 - thresh_pm ))
  if [ "${used_pm:-0}" -ge $(( thresh_pm + span * 4 / 5 )) ]; then
    ctx_warn_color="\033[38;5;196m"   # bright red: about to run out
  elif [ "${used_pm:-0}" -ge $(( thresh_pm + span / 2 )) ]; then
    ctx_warn_color="\033[38;5;208m"   # orange
  else
    ctx_warn_color="\033[38;5;178m"   # yellow/gold: time to clear
  fi
fi

# Shorten home dir
short_cwd=$(echo "$cwd" | sed "s|^$HOME|~|")

# Git info
git_branch=$(git -C "$cwd" --no-optional-locks branch --show-current 2>/dev/null)
remote_url=$(git -C "$cwd" --no-optional-locks remote get-url origin 2>/dev/null)

# Convert remote URL to HTTPS for hyperlink
repo_name=""
repo_https=""
if [ -n "$remote_url" ]; then
  # Handle git@github.com:user/repo.git and https://github.com/user/repo.git
  repo_https=$(echo "$remote_url" | sed -e 's|^git@github.com:|https://github.com/|' -e 's|\.git$||')
  # Extract user/repo
  repo_name=$(echo "$repo_https" | sed -e 's|.*github.com/||')
fi

# ── colors ───────────────────────────────────────────────────
reset="\033[0m"
dim="\033[2m"
muted_blue="\033[38;5;67m"     # cwd
muted_cyan="\033[38;5;73m"     # context hex
muted_magenta="\033[38;5;133m" # 5hr hex
muted_orange="\033[38;5;173m"  # 7day hex
muted_green="\033[38;5;71m"    # branch
muted_teal="\033[38;5;109m"    # repo link
muted_gold="\033[38;5;178m"    # cost
sep_color="\033[38;5;238m"     # separators

# ── helpers ──────────────────────────────────────────────────
# High-fidelity progress bar using Unicode fractional blocks
# Usage: progress_bar <percentage> <fg_color> <width>
# Uses ▏▎▍▌▋▊▉█ for 8 sub-character levels of precision
progress_bar() {
  pct="$1"
  fg="$2"
  width="${3:-5}"
  empty_color="\033[38;5;238m"

  if [ -z "$pct" ]; then
    # No data — empty bar with background
    printf '%b' "\033[48;5;238m"
    i=0; while [ "$i" -lt "$width" ]; do printf ' '; i=$((i+1)); done
    printf '%b' "$reset"
    return
  fi

  int_pct=$(printf "%.0f" "$pct")
  [ "$int_pct" -lt 0 ] 2>/dev/null && int_pct=0
  [ "$int_pct" -gt 100 ] 2>/dev/null && int_pct=100

  # fill_eighths = total eighth-blocks to fill (0 to width*8)
  fill_eighths=$(( int_pct * width * 8 / 100 ))
  full=$(( fill_eighths / 8 ))
  frac=$(( fill_eighths % 8 ))
  empty=$(( width - full - (frac > 0 ? 1 : 0) ))

  # Fractional block chars indexed 0-7 (0 = empty, 1-7 = ▏▎▍▌▋▊▉)
  frac_char=""
  case "$frac" in
    1) frac_char="▏";; 2) frac_char="▎";; 3) frac_char="▍";;
    4) frac_char="▌";; 5) frac_char="▋";; 6) frac_char="▊";;
    7) frac_char="▉";; *) frac_char="";;
  esac

  # Build bar with background color to fill gaps behind fractional blocks
  bar_bg="\033[48;5;238m"
  bar=""
  i=0; while [ "$i" -lt "$full" ]; do bar="${bar}█"; i=$((i+1)); done
  if [ -n "$frac_char" ]; then bar="${bar}${frac_char}"; fi
  emp=""
  i=0; while [ "$i" -lt "$empty" ]; do emp="${emp} "; i=$((i+1)); done

  printf '%b%b%s%s%b' "$bar_bg" "$fg" "$bar" "$emp" "$reset"
}

# Claude Code captures stdout, so `tput cols` can't read the real terminal
# width and returns stale/fallback values — causing the right side to overflow
# and get truncated to "...". Claude Code sets $COLUMNS to the true width
# (v2.1.153+); prefer it, but it can arrive as 0 or non-numeric, so validate
# and fall back to tput then 80. A small safety margin keeps the right-aligned
# content clear of the interface's built-in edge padding.
cols=$COLUMNS
case "$cols" in ''|*[!0-9]*) cols=$(tput cols 2>/dev/null);; esac
case "$cols" in ''|*[!0-9]*) cols=80;; esac
[ "$cols" -lt 20 ] && cols=80
# Claude Code's status line reserves a few columns on the right; a line that
# fills past ~COLUMNS-4 gets truncated to "...". Empirically measured at 4.
cols=$(( cols - 4 ))

# Right-align helper: takes left text, right text, and visible lengths
# Outputs: left + padding + right
align_lr() {
  left_text="$1"
  right_text="$2"
  left_len="$3"
  right_len="$4"
  gap=$(( cols - left_len - right_len ))
  [ "$gap" -lt 1 ] && gap=1
  padding=$(printf '%*s' "$gap" '')
  printf '%b%s%b' "$left_text" "$padding" "$right_text"
}

# Visible length in characters (dash's ${#var} counts bytes)
vlen() { jq -rn --arg s "$1" '$s | length'; }

# Shorten text to a maximum width, marking the cut with "…"
# Usage: fit <text> <max> <start|end>   (which side gets cut off)
fit() {
  jq -rn --arg s "$1" --argjson m "$2" --arg side "$3" '
    if ($s | length) <= $m then $s
    elif $m < 1 then ""
    elif $m == 1 then "…"
    elif $side == "start" then "…" + $s[-($m - 1):]
    else $s[:$m - 1] + "…" end'
}

# ── context bar with configurable clear threshold ─────────────
# Renders per-character: cyan before the threshold, warning color from the
# character that contains it onward. Threshold position and colors come from
# the "clear threshold" block above.
# Usage: context_bar <fill_permille> <width>
context_bar() {
  fill_pm="$1"
  width="${2:-5}"
  normal_color="$ctx_normal_color"
  warn_color="$ctx_warn_color"

  if [ -z "$fill_pm" ]; then
    printf '%b' "\033[48;5;238m"
    i=0; while [ "$i" -lt "$width" ]; do printf ' '; i=$((i+1)); done
    printf '%b' "$reset"
    return
  fi

  fill_eighths=$(( fill_pm * width * 8 / 1000 ))
  thresh_eighths=$(( thresh_pm * width * 8 / 1000 ))

  # Render character by character (bg color fills gaps behind fractional blocks)
  bar_bg="\033[48;5;238m"
  printf '%b' "$bar_bg"
  pos=0
  while [ "$pos" -lt "$width" ]; do
    char_start=$(( pos * 8 ))
    char_end=$(( (pos + 1) * 8 ))

    # How many eighths of this character are filled
    if [ "$fill_eighths" -ge "$char_end" ]; then
      level=8
    elif [ "$fill_eighths" -gt "$char_start" ]; then
      level=$(( fill_eighths - char_start ))
    else
      level=0
    fi

    # Color: warn from the character containing the threshold onward, so the
    # bar changes color as soon as the threshold is crossed (warn_color is
    # still cyan until then). Once past, the bar's leading character is always
    # warn-colored too, in case the fill stops exactly on the threshold's
    # character boundary.
    if [ "$char_end" -gt "$thresh_eighths" ] \
       || { [ "$past_clear" -eq 1 ] && [ "$fill_eighths" -gt "$char_start" ] && [ "$fill_eighths" -le "$char_end" ]; }; then
      color="$warn_color"
    else
      color="$normal_color"
    fi

    if [ "$level" -eq 8 ]; then
      printf '%b█' "$color"
    elif [ "$level" -eq 0 ]; then
      printf ' '
    else
      printf '%b' "$color"
      case "$level" in
        1) printf '▏';; 2) printf '▎';; 3) printf '▍';;
        4) printf '▌';; 5) printf '▋';; 6) printf '▊';;
        7) printf '▉';;
      esac
    fi

    pos=$(( pos + 1 ))
  done
  printf '%b' "$reset"
}

# ── line 1: cwd + progress bars ──────────────────────────────
bar_w=5

sep="${sep_color}·${reset}"

bar_ctx=$(context_bar "$used_pm" "$bar_w")
bar_5h=$(progress_bar "$rate_5h" "$muted_magenta" "$bar_w")
bar_7d=$(progress_bar "$rate_7d" "$muted_orange" "$bar_w")

right1="${bar_ctx} ${bar_5h} ${bar_7d}"
# Visible length: 3 bars × width + 2 spaces
right1_len=$(( bar_w * 3 + 2 ))

# Left side gets whatever the bars leave; long paths keep their end
short_cwd=$(fit "$short_cwd" $(( cols - right1_len - 1 )) start)
left1="${muted_blue}${short_cwd}${reset}"
left1_len=$(vlen "$short_cwd")

line1=$(align_lr "$left1" "$right1" "$left1_len" "$right1_len")

# ── line 2: repo link + branch ··· bar-aligned metrics ──────
# Right side: three values aligned vertically under the line-1 bars —
#   context tokens (under context bar) · 5h renewal (under 5h bar) · cost (under 7d bar)

# Current context size in tokens (e.g. 842, 9.4k, 52k, 1.0M)
ctx_str=""
if [ -n "$ctx_tokens" ]; then
  if [ "$ctx_tokens" -ge 1000000 ]; then
    ctx_str=$(awk -v n="$ctx_tokens" 'BEGIN{printf "%.1fM", n/1000000}')
  elif [ "$ctx_tokens" -ge 10000 ]; then
    ctx_str="$(( ctx_tokens / 1000 ))k"
  elif [ "$ctx_tokens" -ge 1000 ]; then
    ctx_str=$(awk -v n="$ctx_tokens" 'BEGIN{printf "%.1fk", n/1000}')
  else
    ctx_str="$ctx_tokens"
  fi
fi

# Time until the 5-hour limit renews (resets_at is unix epoch seconds)
renew_str=""
if [ -n "$reset_5h" ]; then
  remain=$(( reset_5h - $(date +%s) ))
  if [ "$remain" -gt 0 ]; then
    r_h=$(( remain / 3600 ))
    r_m=$(( (remain % 3600) / 60 ))
    if [ "$r_h" -gt 0 ]; then
      renew_str=$(printf '%dh%02dm' "$r_h" "$r_m")
    else
      renew_str=$(printf '%dm' "$r_m")
    fi
  fi
fi

# Cost
cost_str=""
[ -n "$cost" ] && cost_str=$(printf '$%.2f' "$cost")

# cell <text> <color>: print the text centered in a bar_w-wide column.
# Cells match the line-1 bar geometry so values line up under their bars.
cell() {
  c_text="$1"; c_color="$2"; c_len=${#c_text}
  if [ "$c_len" -ge "$bar_w" ]; then
    printf '%b%s%b' "$c_color" "$c_text" "$reset"
  else
    pad=$(( bar_w - c_len )); pl=$(( pad / 2 )); pr=$(( pad - pl ))
    printf '%*s%b%s%b%*s' "$pl" '' "$c_color" "$c_text" "$reset" "$pr" ''
  fi
}
# visible width of a cell = max(text length, bar_w)
cellvis() { _l=${#1}; [ "$_l" -ge "$bar_w" ] && printf '%s' "$_l" || printf '%s' "$bar_w"; }

right2="$(cell "$ctx_str" "$ctx_warn_color") $(cell "$renew_str" "$muted_magenta") $(cell "$cost_str" "$muted_gold")"
right2_len=$(( $(cellvis "$ctx_str") + 1 + $(cellvis "$renew_str") + 1 + $(cellvis "$cost_str") ))

# Left side gets whatever the metrics leave. Repo and branch share it: a short
# one keeps its full name, and if both are long they get half each.
repo_text="${repo_name:-no remote}"
repo_len=$(vlen "$repo_text"); branch_len=$(vlen "$git_branch")
avail=$(( cols - right2_len - 1 ))
if [ -n "$git_branch" ]; then
  avail=$(( avail - 3 ))   # " · "
  if [ $(( repo_len + branch_len )) -gt "$avail" ]; then
    half=$(( avail / 2 ))
    if [ "$branch_len" -le "$half" ]; then
      repo_text=$(fit "$repo_text" $(( avail - branch_len )) start)
    elif [ "$repo_len" -le "$half" ]; then
      git_branch=$(fit "$git_branch" $(( avail - repo_len )) end)
    else
      repo_text=$(fit "$repo_text" $(( avail - half )) start)
      git_branch=$(fit "$git_branch" "$half" end)
    fi
  fi
else
  repo_text=$(fit "$repo_text" "$avail" start)
fi
repo_len=$(vlen "$repo_text"); branch_len=$(vlen "$git_branch")

left2=""
left2_len=0

if [ -n "$repo_name" ] && [ -n "$repo_https" ]; then
  # OSC 8 clickable hyperlink
  link="\033]8;;${repo_https}\007${muted_teal}${repo_text}${reset}\033]8;;\007"
  left2="${link}"
  left2_len=$repo_len
else
  left2="${dim}${repo_text}${reset}"
  left2_len=$repo_len
fi

if [ -n "$git_branch" ]; then
  left2="${left2} ${sep} ${muted_green}${git_branch}${reset}"
  left2_len=$(( left2_len + 3 + $branch_len ))
fi

line2=$(align_lr "$left2" "$right2" "$left2_len" "$right2_len")

# ── output ───────────────────────────────────────────────────
printf '%b\n%b\n' "$line1" "$line2"
