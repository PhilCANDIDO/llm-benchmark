#!/usr/bin/env bash
#===============================================================================
# benchmark_common.sh - Shared functions for LLM benchmark scripts
#===============================================================================
#
# This library provides common functions used by both benchmark_ollama.sh
# and benchmark_openrouter.sh to avoid code duplication and simplify maintenance.
#
# USAGE:
#   source "$(dirname "$0")/lib/benchmark_common.sh"
#
# DEPENDENCIES:
#   - bash (4.0+)
#   - jq
#   - curl
#
#===============================================================================

# Prevent multiple sourcing
if [[ -n "${_BENCHMARK_COMMON_LOADED:-}" ]]; then
    return 0
fi
_BENCHMARK_COMMON_LOADED=1

#-------------------------------------------------------------------------------
# Colors for output
#-------------------------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color
BOLD='\033[1m'

#-------------------------------------------------------------------------------
# Logging function
#-------------------------------------------------------------------------------
log() {
    local level="$1"
    shift
    local message="$*"
    local timestamp
    timestamp=$(date '+%Y-%m-%d %H:%M:%S')

    local color=""
    case "$level" in
        INFO)  color="$BLUE" ;;
        WARN)  color="$YELLOW" ;;
        ERROR) color="$RED" ;;
        OK)    color="$GREEN" ;;
        *)     color="$NC" ;;
    esac

    # Print to stderr with color
    echo -e "${color}[${timestamp}] [${level}]${NC} ${message}" >&2

    # Write to log file if configured (without colors)
    if [[ -n "${LOG_FILE:-}" ]]; then
        echo "[${timestamp}] [${level}] ${message}" >> "$LOG_FILE"
    fi
}

#-------------------------------------------------------------------------------
# Check dependencies
#-------------------------------------------------------------------------------
check_dependencies() {
    local missing=()

    if ! command -v jq &> /dev/null; then
        missing+=("jq")
    fi

    if ! command -v curl &> /dev/null; then
        missing+=("curl")
    fi

    if [[ ${#missing[@]} -gt 0 ]]; then
        log ERROR "Missing dependencies: ${missing[*]}"
        log ERROR "Install with: sudo apt install ${missing[*]}"
        exit 1
    fi
}

#-------------------------------------------------------------------------------
# Load models from configuration file
#-------------------------------------------------------------------------------
load_models() {
    local models_file="$1"

    if [[ ! -f "$models_file" ]]; then
        log ERROR "Models file not found: $models_file"
        exit 1
    fi

    local models=()
    while IFS= read -r line || [[ -n "$line" ]]; do
        # Skip empty lines and comments
        line=$(echo "$line" | sed 's/#.*//' | xargs)
        if [[ -n "$line" ]]; then
            models+=("$line")
        fi
    done < "$models_file"

    if [[ ${#models[@]} -eq 0 ]]; then
        log ERROR "No models found in $models_file"
        exit 1
    fi

    printf '%s\n' "${models[@]}"
}

#-------------------------------------------------------------------------------
# Load prompts from JSON file
#-------------------------------------------------------------------------------
load_prompts() {
    local prompts_file="$1"

    if [[ ! -f "$prompts_file" ]]; then
        log ERROR "Prompts file not found: $prompts_file"
        exit 1
    fi

    # Validate JSON
    if ! jq empty "$prompts_file" 2>/dev/null; then
        log ERROR "Invalid JSON in prompts file: $prompts_file"
        exit 1
    fi

    local count
    count=$(jq 'length' "$prompts_file")

    if [[ "$count" -eq 0 ]]; then
        log ERROR "No prompts found in $prompts_file"
        exit 1
    fi

    echo "$count"
}

#-------------------------------------------------------------------------------
# Get prompt by index
#-------------------------------------------------------------------------------
get_prompt() {
    local index="$1"
    local prompts_file="$2"
    jq -r ".[$index].prompt // empty" "$prompts_file"
}

get_prompt_id() {
    local index="$1"
    local prompts_file="$2"
    jq -r ".[$index].id // \"P$index\"" "$prompts_file"
}

get_prompt_name() {
    local index="$1"
    local prompts_file="$2"
    jq -r ".[$index].name // \"Prompt $index\"" "$prompts_file"
}

#-------------------------------------------------------------------------------
# Sanitize string for use as filename (remove/replace unsafe characters)
#-------------------------------------------------------------------------------
sanitize_filename() {
    local input="$1"
    # Replace colons, slashes, and other unsafe characters with underscores
    # Keep alphanumeric, dash, underscore, and dot
    echo "$input" | sed 's/[^a-zA-Z0-9._-]/_/g' | sed 's/__*/_/g' | sed 's/^_//' | sed 's/_$//'
}

#-------------------------------------------------------------------------------
# Escape string for CSV
#-------------------------------------------------------------------------------
csv_escape() {
    local value="$1"
    # If value contains comma, quote, or newline, wrap in quotes and escape internal quotes
    if [[ "$value" =~ [,\"\n\r] ]]; then
        value="${value//\"/\"\"}"
        value="\"$value\""
    fi
    echo "$value"
}

#-------------------------------------------------------------------------------
# Initialize CSV file
#-------------------------------------------------------------------------------
init_csv() {
    local output_file="$1"
    local overwrite="$2"

    local csv_dir
    csv_dir=$(dirname "$output_file")

    # Create directory if needed
    if [[ ! -d "$csv_dir" ]]; then
        mkdir -p "$csv_dir"
        log INFO "Created output directory: $csv_dir"
    fi

    # Write header if file doesn't exist or overwrite is set
    if [[ ! -f "$output_file" ]] || [[ "$overwrite" == "true" ]]; then
        # Write UTF-8 BOM for Excel compatibility, then CSV header
        printf '\xEF\xBB\xBF' > "$output_file"
        echo "timestamp,model,prompt_id,run_type,run_index,temperature,max_tokens,prompt_tokens,completion_tokens,prompt_tokens_per_s,completion_tokens_per_s,load_duration_s,prompt_eval_duration_s,eval_duration_s,total_duration_s,status,error_message,prompt_result_score" >> "$output_file"
        log INFO "Initialized CSV file: $output_file"
    else
        log INFO "Appending to existing CSV file: $output_file"
    fi
}

#-------------------------------------------------------------------------------
# Write a result line to CSV
#-------------------------------------------------------------------------------
write_csv_line() {
    local output_file="$1"
    local timestamp="$2"
    local model="$3"
    local prompt_id="$4"
    local run_type="$5"
    local run_index="$6"
    local temp="$7"
    local max_tok="$8"
    local prompt_tokens="$9"
    local completion_tokens="${10}"
    local prompt_tps="${11}"
    local completion_tps="${12}"
    local load_dur="${13}"
    local prompt_eval_dur="${14}"
    local eval_dur="${15}"
    local total_dur="${16}"
    local status="${17}"
    local error_msg="${18}"

    # Escape error message for CSV
    error_msg=$(csv_escape "$error_msg")

    # prompt_result_score is empty (blank), to be filled by user (1-5 scale)
    local prompt_result_score=""
    echo "${timestamp},${model},${prompt_id},${run_type},${run_index},${temp},${max_tok},${prompt_tokens},${completion_tokens},${prompt_tps},${completion_tps},${load_dur},${prompt_eval_dur},${eval_dur},${total_dur},${status},${error_msg},${prompt_result_score}" >> "$output_file"
}

#-------------------------------------------------------------------------------
# Save response to file (only for measured runs)
#-------------------------------------------------------------------------------
save_response() {
    local save_responses_dir="$1"
    local model="$2"
    local prompt_id="$3"
    local run_index="$4"
    local prompt_text="$5"
    local response_text="$6"

    if [[ -z "$save_responses_dir" ]]; then
        return 0
    fi

    # Create directory if needed
    if [[ ! -d "$save_responses_dir" ]]; then
        mkdir -p "$save_responses_dir"
        log INFO "Created responses directory: $save_responses_dir"
    fi

    # Sanitize model name for filename
    local safe_model
    safe_model=$(sanitize_filename "$model")

    # Create filename: model_promptid_runindex.txt
    local filename="${safe_model}_${prompt_id}_run${run_index}.txt"
    local filepath="${save_responses_dir}/${filename}"

    # Write prompt and response to file with clear sections
    {
        echo "==============================================================================="
        echo "PROMPT"
        echo "==============================================================================="
        echo ""
        echo "$prompt_text"
        echo ""
        echo "==============================================================================="
        echo "RESPONSE"
        echo "==============================================================================="
        echo ""
        echo "$response_text"
    } > "$filepath"
    log INFO "Saved response to: $filepath"
}

#-------------------------------------------------------------------------------
# Show progress
#-------------------------------------------------------------------------------
show_progress() {
    local model_idx="$1"
    local model_total="$2"
    local model_name="$3"
    local prompt_idx="$4"
    local prompt_total="$5"
    local prompt_id="$6"
    local run_idx="$7"
    local run_total="$8"
    local run_type="$9"

    echo -e "${CYAN}${BOLD}Model ${model_idx}/${model_total}:${NC} ${model_name} ${CYAN}|${NC} ${BOLD}Prompt ${prompt_idx}/${prompt_total}:${NC} ${prompt_id} ${CYAN}|${NC} ${BOLD}Run ${run_idx}/${run_total}${NC} (${run_type})"
}

#-------------------------------------------------------------------------------
# Print summary
#-------------------------------------------------------------------------------
print_summary() {
    local start_time="$1"
    local total_success="$2"
    local total_errors="$3"
    local output_file="$4"
    local log_file="${5:-}"

    local end_time
    end_time=$(date +%s)
    local duration=$((end_time - start_time))
    local hours=$((duration / 3600))
    local minutes=$(( (duration % 3600) / 60 ))
    local seconds=$((duration % 60))

    echo ""
    echo -e "${BOLD}============================================${NC}"
    echo -e "${BOLD}           BENCHMARK COMPLETE${NC}"
    echo -e "${BOLD}============================================${NC}"
    echo ""
    echo -e "  ${GREEN}✓ Success:${NC} ${total_success}"
    echo -e "  ${RED}✗ Errors:${NC}  ${total_errors}"
    echo -e "  ${BLUE}⏱ Duration:${NC} ${hours}h ${minutes}m ${seconds}s"
    echo ""
    echo -e "  ${BOLD}Output:${NC} ${output_file}"
    if [[ -n "$log_file" ]]; then
        echo -e "  ${BOLD}Log:${NC}    ${log_file}"
    fi
    echo ""
    echo -e "${BOLD}============================================${NC}"
}

#-------------------------------------------------------------------------------
# Initialize log file
#-------------------------------------------------------------------------------
init_log_file() {
    local log_file="$1"

    if [[ -n "$log_file" ]]; then
        local log_dir
        log_dir=$(dirname "$log_file")
        if [[ ! -d "$log_dir" ]] && [[ "$log_dir" != "." ]]; then
            mkdir -p "$log_dir"
        fi
        : > "$log_file"  # Truncate or create log file
        log INFO "Logging to: $log_file"
    fi
}

#-------------------------------------------------------------------------------
# Load system prompt from file
#-------------------------------------------------------------------------------
load_system_prompt() {
    local system_prompt_file="$1"

    if [[ -z "$system_prompt_file" ]]; then
        echo ""
        return 0
    fi

    if [[ ! -f "$system_prompt_file" ]]; then
        log ERROR "System prompt file not found: $system_prompt_file"
        exit 1
    fi

    # Read the entire file content
    local content
    content=$(cat "$system_prompt_file")

    if [[ -z "$content" ]]; then
        log WARN "System prompt file is empty: $system_prompt_file"
    fi

    echo "$content"
}
