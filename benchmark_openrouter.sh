#!/usr/bin/env bash
#===============================================================================
# benchmark_openrouter.sh - Benchmark LLM models via OpenRouter API
#===============================================================================
#
# USAGE:
#   ./benchmark_openrouter.sh [OPTIONS]
#
# DESCRIPTION:
#   Execute a battery of test prompts on all configured OpenRouter models and
#   export performance metrics to CSV. Includes warmup runs for accurate
#   measurements.
#
# OPTIONS:
#   --config <path>         OpenRouter config file with API key (default: ./openrouter.conf)
#   --models-file <path>    Models configuration file (default: ./openrouter_models.conf)
#   --prompts-file <path>   Prompts JSON file (default: ./prompts.json)
#   --out <path>            Output CSV file (default: ./results/openrouter_benchmark.csv)
#   --runs <n>              Number of measured runs per prompt (default: 1)
#   --warmup                Enable warmup run before measured runs (default: disabled)
#   --temperature <float>   Generation temperature (default: 0.2)
#   --max-tokens <n>        Maximum tokens to generate (default: 0, unlimited)
#   --timeout <seconds>     HTTP timeout in seconds (default: 120)
#   --overwrite             Overwrite existing CSV file (default: append)
#   --fail-fast             Stop on first error
#   --log-file <path>       Log file path (optional)
#   --save-responses <dir>  Save LLM responses to text files in specified directory
#   --system-prompt-file <path>  File containing system prompt to use for all requests
#   --debug-dir <dir>       Save raw API responses and metrics to JSON files for debugging
#   --list-models           List available models from OpenRouter and exit
#   --list-models-free      List only free models from OpenRouter and exit
#   --help                  Show this help message
#
# EXAMPLES:
#   # List available models
#   ./benchmark_openrouter.sh --list-models
#
#   # List free models only
#   ./benchmark_openrouter.sh --list-models-free
#
#   # Run benchmark with defaults
#   ./benchmark_openrouter.sh
#
#   # Run with custom settings
#   ./benchmark_openrouter.sh --runs 3 --warmup --temperature 0.1 --timeout 180
#
#   # Overwrite previous results
#   ./benchmark_openrouter.sh --overwrite --out ./results/new_benchmark.csv
#
# DEPENDENCIES:
#   - bash (4.0+)
#   - jq
#   - curl
#
# FILES:
#   openrouter.conf        - API key configuration (OPENROUTER_API_KEY=sk-or-...)
#   openrouter_models.conf - List of models to test (one per line, # for comments)
#   prompts.json           - JSON array of prompt objects with id, name, prompt fields
#
#===============================================================================

set -uo pipefail

#-------------------------------------------------------------------------------
# Load shared library
#-------------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/benchmark_common.sh
source "${SCRIPT_DIR}/lib/benchmark_common.sh"

#-------------------------------------------------------------------------------
# Default configuration
#-------------------------------------------------------------------------------
CONFIG_FILE="./openrouter.conf"
MODELS_FILE="./openrouter_models.conf"
PROMPTS_FILE="./prompts.json"
OUTPUT_FILE="./results/openrouter_benchmark.csv"
NUM_RUNS=1
ENABLE_WARMUP=false
TEMPERATURE=0.2
MAX_TOKENS=0
BASE_URL="https://openrouter.ai/api/v1"
TIMEOUT=120
OVERWRITE=false
FAIL_FAST=false
LOG_FILE=""
SAVE_RESPONSES_DIR=""
SYSTEM_PROMPT_FILE=""
SYSTEM_PROMPT=""
DEBUG_DIR=""
LIST_MODELS=false
LIST_MODELS_FREE=false

# API Key (loaded from config file)
OPENROUTER_API_KEY=""

#-------------------------------------------------------------------------------
# Global counters
#-------------------------------------------------------------------------------
TOTAL_SUCCESS=0
TOTAL_ERRORS=0
START_TIME=""

#-------------------------------------------------------------------------------
# Show usage/help
#-------------------------------------------------------------------------------
show_help() {
    head -52 "$0" | tail -50 | sed 's/^#//' | sed 's/^!//'
    exit 0
}

#-------------------------------------------------------------------------------
# Load API key from config file
#-------------------------------------------------------------------------------
load_config() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        log ERROR "Config file not found: $CONFIG_FILE"
        log ERROR "Create it with: echo 'OPENROUTER_API_KEY=sk-or-...' > $CONFIG_FILE"
        exit 1
    fi

    # Source the config file
    # shellcheck source=/dev/null
    source "$CONFIG_FILE"

    if [[ -z "${OPENROUTER_API_KEY:-}" ]]; then
        log ERROR "OPENROUTER_API_KEY not set in $CONFIG_FILE"
        exit 1
    fi

    # Validate API key format
    if [[ ! "$OPENROUTER_API_KEY" =~ ^sk-or- ]]; then
        log WARN "API key doesn't start with 'sk-or-', verify it's correct"
    fi
}

#-------------------------------------------------------------------------------
# Parse command line arguments
#-------------------------------------------------------------------------------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --config)
                CONFIG_FILE="$2"
                shift 2
                ;;
            --models-file)
                MODELS_FILE="$2"
                shift 2
                ;;
            --prompts-file)
                PROMPTS_FILE="$2"
                shift 2
                ;;
            --out)
                OUTPUT_FILE="$2"
                shift 2
                ;;
            --runs)
                NUM_RUNS="$2"
                shift 2
                ;;
            --temperature)
                TEMPERATURE="$2"
                shift 2
                ;;
            --max-tokens)
                MAX_TOKENS="$2"
                shift 2
                ;;
            --timeout)
                TIMEOUT="$2"
                shift 2
                ;;
            --warmup)
                ENABLE_WARMUP=true
                shift
                ;;
            --overwrite)
                OVERWRITE=true
                shift
                ;;
            --fail-fast)
                FAIL_FAST=true
                shift
                ;;
            --log-file)
                LOG_FILE="$2"
                shift 2
                ;;
            --save-responses)
                SAVE_RESPONSES_DIR="$2"
                shift 2
                ;;
            --system-prompt-file)
                SYSTEM_PROMPT_FILE="$2"
                shift 2
                ;;
            --debug-dir)
                DEBUG_DIR="$2"
                shift 2
                ;;
            --list-models)
                LIST_MODELS=true
                shift
                ;;
            --list-models-free)
                LIST_MODELS_FREE=true
                shift
                ;;
            --help|-h)
                show_help
                ;;
            *)
                log ERROR "Unknown option: $1"
                log ERROR "Use --help for usage information"
                exit 1
                ;;
        esac
    done
}

#-------------------------------------------------------------------------------
# List available models from OpenRouter
#-------------------------------------------------------------------------------
list_models_openrouter() {
    local free_only="$1"
    log INFO "Fetching available models from OpenRouter API..."

    local response
    local http_code

    response=$(curl -s -w "\n%{http_code}" --max-time "$TIMEOUT" \
        -H "Authorization: Bearer $OPENROUTER_API_KEY" \
        "${BASE_URL}/models" 2>/dev/null)
    http_code=$(echo "$response" | tail -n1)
    response=$(echo "$response" | sed '$d')

    if [[ "$http_code" != "200" ]]; then
        log ERROR "Failed to connect to OpenRouter API (HTTP $http_code)"
        log ERROR "Check your API key in $CONFIG_FILE"
        exit 1
    fi

    echo ""
    if [[ "$free_only" == "true" ]]; then
        echo -e "${BOLD}Free models available on OpenRouter:${NC}"
    else
        echo -e "${BOLD}Available models on OpenRouter:${NC}"
    fi
    echo "--------------------------------------------------------------------------------"
    printf "%-50s %15s %15s\n" "MODEL ID" "PROMPT $/1M" "COMPLETION $/1M"
    echo "--------------------------------------------------------------------------------"

    if [[ "$free_only" == "true" ]]; then
        # List only free models (prompt price = 0)
        echo "$response" | jq -r '.data[] | select(.pricing.prompt == "0" or .pricing.prompt == 0) | "\(.id)|\(.pricing.prompt)|\(.pricing.completion)"' | sort | while IFS='|' read -r model prompt_price completion_price; do
            printf "%-50s %15s %15s\n" "$model" "$prompt_price" "$completion_price"
        done
    else
        # List all models with pricing
        echo "$response" | jq -r '.data[] | "\(.id)|\(.pricing.prompt)|\(.pricing.completion)"' | sort | while IFS='|' read -r model prompt_price completion_price; do
            printf "%-50s %15s %15s\n" "$model" "$prompt_price" "$completion_price"
        done
    fi

    echo "--------------------------------------------------------------------------------"
    echo ""
    echo "Copy the model IDs to your openrouter_models.conf file (one per line)"
    exit 0
}

#-------------------------------------------------------------------------------
# Call OpenRouter API
#-------------------------------------------------------------------------------
call_openrouter() {
    local model="$1"
    local prompt="$2"

    # Build JSON payload safely with jq
    local payload
    if [[ "$MAX_TOKENS" -eq 0 ]]; then
        if [[ -n "$SYSTEM_PROMPT" ]]; then
            payload=$(jq -n \
                --arg model "$model" \
                --arg prompt "$prompt" \
                --arg system "$SYSTEM_PROMPT" \
                --argjson temperature "$TEMPERATURE" \
                '{
                    model: $model,
                    messages: [
                        {
                            role: "system",
                            content: $system
                        },
                        {
                            role: "user",
                            content: $prompt
                        }
                    ],
                    temperature: $temperature
                }')
        else
            payload=$(jq -n \
                --arg model "$model" \
                --arg prompt "$prompt" \
                --argjson temperature "$TEMPERATURE" \
                '{
                    model: $model,
                    messages: [
                        {
                            role: "user",
                            content: $prompt
                        }
                    ],
                    temperature: $temperature
                }')
        fi
    else
        if [[ -n "$SYSTEM_PROMPT" ]]; then
            payload=$(jq -n \
                --arg model "$model" \
                --arg prompt "$prompt" \
                --arg system "$SYSTEM_PROMPT" \
                --argjson temperature "$TEMPERATURE" \
                --argjson max_tokens "$MAX_TOKENS" \
                '{
                    model: $model,
                    messages: [
                        {
                            role: "system",
                            content: $system
                        },
                        {
                            role: "user",
                            content: $prompt
                        }
                    ],
                    temperature: $temperature,
                    max_tokens: $max_tokens
                }')
        else
            payload=$(jq -n \
                --arg model "$model" \
                --arg prompt "$prompt" \
                --argjson temperature "$TEMPERATURE" \
                --argjson max_tokens "$MAX_TOKENS" \
                '{
                    model: $model,
                    messages: [
                        {
                            role: "user",
                            content: $prompt
                        }
                    ],
                    temperature: $temperature,
                    max_tokens: $max_tokens
                }')
        fi
    fi

    # Make API call
    local response
    local http_code

    response=$(curl -s -w "\n%{http_code}" \
        --max-time "$TIMEOUT" \
        -H "Authorization: Bearer $OPENROUTER_API_KEY" \
        -H "Content-Type: application/json" \
        -H "HTTP-Referer: https://github.com/pcandido/llm-benchmark" \
        -H "X-Title: LLM Benchmark Tool" \
        -d "$payload" \
        "${BASE_URL}/chat/completions" 2>/dev/null)

    http_code=$(echo "$response" | tail -n1)
    response=$(echo "$response" | sed '$d')

    # Return response and http code
    echo "$response"
    echo "HTTP_CODE:$http_code"
}

#-------------------------------------------------------------------------------
# Get generation statistics from OpenRouter
#-------------------------------------------------------------------------------
get_generation_stats() {
    local generation_id="$1"

    # Small delay to allow stats to be available
    sleep 1

    local response
    local http_code

    response=$(curl -s -w "\n%{http_code}" \
        --max-time "$TIMEOUT" \
        -H "Authorization: Bearer $OPENROUTER_API_KEY" \
        "${BASE_URL}/generation?id=${generation_id}" 2>/dev/null)

    http_code=$(echo "$response" | tail -n1)
    response=$(echo "$response" | sed '$d')

    if [[ "$http_code" != "200" ]]; then
        echo "ERROR:Failed to get generation stats (HTTP $http_code)"
        return 1
    fi

    echo "$response"
}

#-------------------------------------------------------------------------------
# Parse OpenRouter response and extract metrics
#-------------------------------------------------------------------------------
parse_openrouter_response() {
    local response="$1"

    # Check if response is valid JSON
    if ! echo "$response" | jq empty 2>/dev/null; then
        echo "ERROR:Invalid JSON response"
        return 1
    fi

    # Check for error in response
    local error
    error=$(echo "$response" | jq -r '.error.message // empty')
    if [[ -n "$error" ]]; then
        echo "ERROR:$error"
        return 1
    fi

    # Extract generation ID for detailed stats
    local generation_id
    generation_id=$(echo "$response" | jq -r '.id // empty')

    # Extract usage from response (basic metrics)
    local prompt_tokens completion_tokens total_tokens
    prompt_tokens=$(echo "$response" | jq -r '.usage.prompt_tokens // 0')
    completion_tokens=$(echo "$response" | jq -r '.usage.completion_tokens // 0')
    total_tokens=$(echo "$response" | jq -r '.usage.total_tokens // 0')

    # Output metrics
    echo "GENERATION_ID:$generation_id"
    echo "PROMPT_TOKENS:$prompt_tokens"
    echo "COMPLETION_TOKENS:$completion_tokens"
    echo "TOTAL_TOKENS:$total_tokens"
}

#-------------------------------------------------------------------------------
# Parse generation statistics
#-------------------------------------------------------------------------------
parse_generation_stats() {
    local stats="$1"

    # Check if response is valid JSON
    if ! echo "$stats" | jq empty 2>/dev/null; then
        echo "LATENCY_MS:0"
        echo "GENERATION_TIME_MS:0"
        echo "TOTAL_COST:0"
        return
    fi

    local latency generation_time total_cost
    latency=$(echo "$stats" | jq -r '.data.latency // 0')
    generation_time=$(echo "$stats" | jq -r '.data.generation_time // 0')
    total_cost=$(echo "$stats" | jq -r '.data.total_cost // 0')

    # Also get native token counts if available (more accurate)
    local native_prompt native_completion
    native_prompt=$(echo "$stats" | jq -r '.data.native_tokens_prompt // empty')
    native_completion=$(echo "$stats" | jq -r '.data.native_tokens_completion // empty')

    echo "LATENCY_MS:$latency"
    echo "GENERATION_TIME_MS:$generation_time"
    echo "TOTAL_COST:$total_cost"
    if [[ -n "$native_prompt" ]]; then
        echo "NATIVE_PROMPT_TOKENS:$native_prompt"
    fi
    if [[ -n "$native_completion" ]]; then
        echo "NATIVE_COMPLETION_TOKENS:$native_completion"
    fi
}

#-------------------------------------------------------------------------------
# Save debug information to JSON file
#-------------------------------------------------------------------------------
save_debug_info() {
    local debug_dir="$1"
    local model="$2"
    local prompt_id="$3"
    local run_type="$4"
    local run_index="$5"
    local api_response="$6"
    local gen_stats_response="$7"
    local calculated_metrics="$8"

    if [[ -z "$debug_dir" ]]; then
        return
    fi

    # Create debug directory if needed
    if [[ ! -d "$debug_dir" ]]; then
        mkdir -p "$debug_dir"
        log INFO "Created debug directory: $debug_dir"
    fi

    # Sanitize model name for filename
    local safe_model
    safe_model=$(sanitize_filename "$model")

    # Create filename
    local filename="${safe_model}_${prompt_id}_${run_type}${run_index}_debug.json"
    local filepath="${debug_dir}/${filename}"

    # Build JSON with all raw data
    jq -n \
        --arg timestamp "$(date '+%Y-%m-%d %H:%M:%S')" \
        --arg model "$model" \
        --arg prompt_id "$prompt_id" \
        --arg run_type "$run_type" \
        --arg run_index "$run_index" \
        --argjson api_response "$api_response" \
        --argjson gen_stats "$gen_stats_response" \
        --argjson calculated "$calculated_metrics" \
        '{
            timestamp: $timestamp,
            model: $model,
            prompt_id: $prompt_id,
            run_type: $run_type,
            run_index: $run_index,
            raw_api_response: $api_response,
            raw_generation_stats: $gen_stats,
            calculated_metrics: $calculated
        }' > "$filepath"

    log INFO "Saved debug info to: $filepath"
}

#-------------------------------------------------------------------------------
# Execute a single benchmark run
#-------------------------------------------------------------------------------
execute_run() {
    local model="$1"
    local prompt="$2"
    local prompt_id="$3"
    local run_type="$4"
    local run_index="$5"

    local timestamp
    timestamp=$(date '+%Y-%m-%d %H:%M:%S')

    # Call API
    local api_output
    api_output=$(call_openrouter "$model" "$prompt")

    # Extract HTTP code and response
    local http_code response
    http_code=$(echo "$api_output" | grep "^HTTP_CODE:" | cut -d: -f2)
    response=$(echo "$api_output" | grep -v "^HTTP_CODE:")

    # Check HTTP status
    if [[ "$http_code" != "200" ]]; then
        local error_msg="HTTP error: $http_code"
        # Try to extract error message from response
        local api_error
        api_error=$(echo "$response" | jq -r '.error.message // empty' 2>/dev/null)
        if [[ -n "$api_error" ]]; then
            error_msg="$error_msg - $api_error"
        fi
        log ERROR "$error_msg (model: $model, prompt: $prompt_id)"
        # Write error line with Ollama-compatible format
        write_csv_line "$OUTPUT_FILE" "$timestamp" "$model" "$prompt_id" "$run_type" "$run_index" \
            "$TEMPERATURE" "$MAX_TOKENS" "0" "0" "0" "0" "0" "0" "0" "0" "error" "$error_msg"
        ((TOTAL_ERRORS++))
        return 1
    fi

    # Parse response
    local metrics
    metrics=$(parse_openrouter_response "$response")

    # Check for parsing error
    if echo "$metrics" | grep -q "^ERROR:"; then
        local error_msg
        error_msg=$(echo "$metrics" | grep "^ERROR:" | cut -d: -f2-)
        log ERROR "$error_msg (model: $model, prompt: $prompt_id)"
        # Write error line with Ollama-compatible format
        write_csv_line "$OUTPUT_FILE" "$timestamp" "$model" "$prompt_id" "$run_type" "$run_index" \
            "$TEMPERATURE" "$MAX_TOKENS" "0" "0" "0" "0" "0" "0" "0" "0" "error" "$error_msg"
        ((TOTAL_ERRORS++))
        return 1
    fi

    # Extract basic metrics (default to 0 if empty)
    local generation_id prompt_tokens completion_tokens
    generation_id=$(echo "$metrics" | grep "^GENERATION_ID:" | cut -d: -f2)
    prompt_tokens=$(echo "$metrics" | grep "^PROMPT_TOKENS:" | cut -d: -f2)
    completion_tokens=$(echo "$metrics" | grep "^COMPLETION_TOKENS:" | cut -d: -f2)
    prompt_tokens="${prompt_tokens:-0}"
    completion_tokens="${completion_tokens:-0}"

    # Get detailed generation statistics from OpenRouter
    # Note: OpenRouter returns times in MILLISECONDS, converted to seconds below
    local latency_s="0"
    local generation_time_s="0"
    local latency_ms="0"
    local generation_time_ms="0"
    local gen_stats_raw="null"

    if [[ -n "$generation_id" ]]; then
        local gen_stats
        gen_stats=$(get_generation_stats "$generation_id")
        if ! echo "$gen_stats" | grep -q "^ERROR:"; then
            # Store raw gen_stats for debug
            gen_stats_raw="$gen_stats"

            local parsed_stats
            parsed_stats=$(parse_generation_stats "$gen_stats")
            # OpenRouter returns times in milliseconds - convert to seconds
            latency_ms=$(echo "$parsed_stats" | grep "^LATENCY_MS:" | cut -d: -f2)
            generation_time_ms=$(echo "$parsed_stats" | grep "^GENERATION_TIME_MS:" | cut -d: -f2)
            latency_s=$(awk "BEGIN {printf \"%.6f\", ${latency_ms:-0} / 1000}")
            generation_time_s=$(awk "BEGIN {printf \"%.6f\", ${generation_time_ms:-0} / 1000}")

            # Use native token counts if available (more accurate)
            local native_prompt native_completion
            native_prompt=$(echo "$parsed_stats" | grep "^NATIVE_PROMPT_TOKENS:" | cut -d: -f2)
            native_completion=$(echo "$parsed_stats" | grep "^NATIVE_COMPLETION_TOKENS:" | cut -d: -f2)
            if [[ -n "$native_prompt" ]]; then
                prompt_tokens="$native_prompt"
            fi
            if [[ -n "$native_completion" ]]; then
                completion_tokens="$native_completion"
            fi
        fi
    fi

    # Calculate Ollama-compatible metrics
    # OpenRouter API returns times in milliseconds, already converted to seconds above:
    #   - latency_s: time-to-first-token (TTFT)
    #   - generation_time_s: token generation time
    # Total duration = latency (TTFT) + generation_time
    local total_duration_s eval_duration_s prompt_eval_duration_s load_duration_s

    # eval_duration = generation_time (time spent generating tokens)
    eval_duration_s=$(awk "BEGIN {printf \"%.6f\", $generation_time_s}")

    # prompt_eval_duration = latency (TTFT = time to process prompt and get first token)
    prompt_eval_duration_s=$(awk "BEGIN {printf \"%.6f\", $latency_s}")

    # total_duration = TTFT + generation_time
    total_duration_s=$(awk "BEGIN {printf \"%.6f\", $latency_s + $generation_time_s}")

    # Load duration not available from OpenRouter API, set to 0
    load_duration_s="0"

    # Calculate tokens per second
    local prompt_tokens_per_s completion_tokens_per_s
    prompt_tokens_per_s=$(awk "BEGIN {
        if ($prompt_eval_duration_s > 0) printf \"%.2f\", $prompt_tokens / $prompt_eval_duration_s
        else printf \"0\"
    }")
    completion_tokens_per_s=$(awk "BEGIN {
        if ($eval_duration_s > 0) printf \"%.2f\", $completion_tokens / $eval_duration_s
        else printf \"0\"
    }")

    # Save debug information if debug directory is specified
    if [[ -n "$DEBUG_DIR" ]]; then
        local calculated_metrics
        calculated_metrics=$(jq -n \
            --arg latency_ms "${latency_ms:-0}" \
            --arg generation_time_ms "${generation_time_ms:-0}" \
            --arg latency_s "$latency_s" \
            --arg generation_time_s "$generation_time_s" \
            --arg prompt_tokens "$prompt_tokens" \
            --arg completion_tokens "$completion_tokens" \
            --arg prompt_eval_duration_s "$prompt_eval_duration_s" \
            --arg eval_duration_s "$eval_duration_s" \
            --arg total_duration_s "$total_duration_s" \
            --arg prompt_tokens_per_s "$prompt_tokens_per_s" \
            --arg completion_tokens_per_s "$completion_tokens_per_s" \
            '{
                raw_latency_ms: ($latency_ms | tonumber),
                raw_generation_time_ms: ($generation_time_ms | tonumber),
                latency_s: ($latency_s | tonumber),
                generation_time_s: ($generation_time_s | tonumber),
                prompt_tokens: ($prompt_tokens | tonumber),
                completion_tokens: ($completion_tokens | tonumber),
                prompt_eval_duration_s: ($prompt_eval_duration_s | tonumber),
                eval_duration_s: ($eval_duration_s | tonumber),
                total_duration_s: ($total_duration_s | tonumber),
                prompt_tokens_per_s: ($prompt_tokens_per_s | tonumber),
                completion_tokens_per_s: ($completion_tokens_per_s | tonumber)
            }')
        save_debug_info "$DEBUG_DIR" "$model" "$prompt_id" "$run_type" "$run_index" \
            "$response" "$gen_stats_raw" "$calculated_metrics"
    fi

    # Save response to file (only for measured runs)
    if [[ "$run_type" == "measured" ]] && [[ -n "$SAVE_RESPONSES_DIR" ]]; then
        local response_text
        response_text=$(echo "$response" | jq -r '.choices[0].message.content // empty')
        if [[ -n "$response_text" ]]; then
            save_response "$SAVE_RESPONSES_DIR" "$model" "$prompt_id" "$run_index" "$prompt" "$response_text"
        fi
    fi

    # Write success line with Ollama-compatible format
    write_csv_line "$OUTPUT_FILE" "$timestamp" "$model" "$prompt_id" "$run_type" "$run_index" \
        "$TEMPERATURE" "$MAX_TOKENS" "$prompt_tokens" "$completion_tokens" \
        "$prompt_tokens_per_s" "$completion_tokens_per_s" \
        "$load_duration_s" "$prompt_eval_duration_s" "$eval_duration_s" "$total_duration_s" \
        "success" ""

    ((TOTAL_SUCCESS++))

    # Log brief result
    log OK "Completed: ${completion_tokens} tokens, ${total_duration_s}s total, ${completion_tokens_per_s} tok/s"

    return 0
}

#-------------------------------------------------------------------------------
# Main benchmark function
#-------------------------------------------------------------------------------
run_benchmark() {
    # Load system prompt if specified
    if [[ -n "$SYSTEM_PROMPT_FILE" ]]; then
        SYSTEM_PROMPT=$(load_system_prompt "$SYSTEM_PROMPT_FILE")
    fi

    log INFO "Starting OpenRouter benchmark"
    log INFO "Configuration:"
    log INFO "  Config file:  $CONFIG_FILE"
    log INFO "  Models file:  $MODELS_FILE"
    log INFO "  Prompts file: $PROMPTS_FILE"
    log INFO "  Output file:  $OUTPUT_FILE"
    if [[ "$ENABLE_WARMUP" == "true" ]]; then
        log INFO "  Runs:         $NUM_RUNS (+ 1 warmup)"
    else
        log INFO "  Runs:         $NUM_RUNS (no warmup)"
    fi
    log INFO "  Temperature:  $TEMPERATURE"
    if [[ "$MAX_TOKENS" -eq 0 ]]; then
        log INFO "  Max tokens:   unlimited"
    else
        log INFO "  Max tokens:   $MAX_TOKENS"
    fi
    log INFO "  Timeout:      ${TIMEOUT}s"
    if [[ -n "$SYSTEM_PROMPT_FILE" ]]; then
        log INFO "  System prompt: $SYSTEM_PROMPT_FILE"
    fi
    if [[ -n "$DEBUG_DIR" ]]; then
        log INFO "  Debug dir:    $DEBUG_DIR"
    fi
    echo ""

    # Load models
    local models=()
    while IFS= read -r model; do
        models+=("$model")
    done < <(load_models "$MODELS_FILE")
    local model_count=${#models[@]}
    log INFO "Loaded $model_count models"

    # Load prompts
    local prompt_count
    prompt_count=$(load_prompts "$PROMPTS_FILE")
    log INFO "Loaded $prompt_count prompts"
    echo ""

    # Initialize CSV
    init_csv "$OUTPUT_FILE" "$OVERWRITE"

    # Calculate total runs
    local warmup_runs=0
    if [[ "$ENABLE_WARMUP" == "true" ]]; then
        warmup_runs=$((model_count * prompt_count))
    fi
    local total_runs=$((model_count * prompt_count * NUM_RUNS + warmup_runs))
    log INFO "Total runs to execute: $total_runs"
    echo ""

    # Record start time
    START_TIME=$(date +%s)

    # Main benchmark loop
    local model_idx=0
    for model in "${models[@]}"; do
        ((model_idx++))

        local prompt_idx=0
        for ((p=0; p<prompt_count; p++)); do
            ((prompt_idx++))

            local prompt_id
            local prompt_text
            prompt_id=$(get_prompt_id "$p" "$PROMPTS_FILE")
            prompt_text=$(get_prompt "$p" "$PROMPTS_FILE")

            # Warmup run (only if enabled)
            if [[ "$ENABLE_WARMUP" == "true" ]]; then
                show_progress "$model_idx" "$model_count" "$model" \
                    "$prompt_idx" "$prompt_count" "$prompt_id" \
                    "0" "$NUM_RUNS" "warmup"

                if ! execute_run "$model" "$prompt_text" "$prompt_id" "warmup" "0"; then
                    if [[ "$FAIL_FAST" == "true" ]]; then
                        log ERROR "Fail-fast enabled, stopping benchmark"
                        print_summary "$START_TIME" "$TOTAL_SUCCESS" "$TOTAL_ERRORS" "$OUTPUT_FILE" "$LOG_FILE"
                        exit 1
                    fi
                fi
            fi

            # Measured runs
            for ((r=1; r<=NUM_RUNS; r++)); do
                show_progress "$model_idx" "$model_count" "$model" \
                    "$prompt_idx" "$prompt_count" "$prompt_id" \
                    "$r" "$NUM_RUNS" "measured"

                if ! execute_run "$model" "$prompt_text" "$prompt_id" "measured" "$r"; then
                    if [[ "$FAIL_FAST" == "true" ]]; then
                        log ERROR "Fail-fast enabled, stopping benchmark"
                        print_summary "$START_TIME" "$TOTAL_SUCCESS" "$TOTAL_ERRORS" "$OUTPUT_FILE" "$LOG_FILE"
                        exit 1
                    fi
                fi
            done
        done
    done

    print_summary "$START_TIME" "$TOTAL_SUCCESS" "$TOTAL_ERRORS" "$OUTPUT_FILE" "$LOG_FILE"
}

#-------------------------------------------------------------------------------
# Main entry point
#-------------------------------------------------------------------------------
main() {
    parse_args "$@"
    check_dependencies

    # Initialize log file if specified
    init_log_file "$LOG_FILE"

    # Load API key from config
    load_config

    if [[ "$LIST_MODELS" == "true" ]]; then
        list_models_openrouter "false"
    elif [[ "$LIST_MODELS_FREE" == "true" ]]; then
        list_models_openrouter "true"
    else
        run_benchmark
    fi
}

main "$@"
