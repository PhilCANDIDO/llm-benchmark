#!/usr/bin/env bash
#===============================================================================
# benchmark_ollama.sh - Benchmark LLM models via Ollama API
#===============================================================================
#
# USAGE:
#   ./benchmark_ollama.sh [OPTIONS]
#
# DESCRIPTION:
#   Execute a battery of test prompts on all configured Ollama models and
#   export performance metrics to CSV. Includes warmup runs for accurate
#   measurements.
#
# OPTIONS:
#   --models-file <path>    Models configuration file (default: ./models.conf)
#   --prompts-file <path>   Prompts JSON file (default: ./prompts.json)
#   --out <path>            Output CSV file (default: ./results/ollama_benchmark.csv)
#   --runs <n>              Number of measured runs per prompt (default: 3)
#   --temperature <float>   Generation temperature (default: 0.2)
#   --max-tokens <n>        Maximum tokens to generate (default: 0, unlimited)
#   --base-url <url>        Ollama API base URL (default: http://localhost:11434)
#   --timeout <seconds>     HTTP timeout in seconds (default: 120)
#   --overwrite             Overwrite existing CSV file (default: append)
#   --fail-fast             Stop on first error
#   --log-file <path>       Log file path (optional)
#   --save-responses <dir>  Save LLM responses to text files in specified directory
#   --system-prompt-file <path>  File containing system prompt to use for all requests
#   --list-models           List available models from Ollama and exit
#   --help                  Show this help message
#
# EXAMPLES:
#   # List available models
#   ./benchmark_ollama.sh --list-models
#
#   # Run benchmark with defaults
#   ./benchmark_ollama.sh
#
#   # Run with custom settings
#   ./benchmark_ollama.sh --runs 5 --temperature 0.1 --timeout 180
#
#   # Overwrite previous results
#   ./benchmark_ollama.sh --overwrite --out ./results/new_benchmark.csv
#
# DEPENDENCIES:
#   - bash (4.0+)
#   - jq
#   - curl
#
# FILES:
#   models.conf   - List of models to test (one per line, # for comments)
#   prompts.json  - JSON array of prompt objects with id, name, prompt fields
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
MODELS_FILE="./models.conf"
PROMPTS_FILE="./prompts.json"
OUTPUT_FILE="./results/ollama_benchmark.csv"
NUM_RUNS=3
TEMPERATURE=0.2
MAX_TOKENS=0
BASE_URL="http://localhost:11434"
TIMEOUT=120
OVERWRITE=false
FAIL_FAST=false
LOG_FILE=""
SAVE_RESPONSES_DIR=""
SYSTEM_PROMPT_FILE=""
SYSTEM_PROMPT=""
LIST_MODELS=false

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
    head -50 "$0" | tail -48 | sed 's/^#//' | sed 's/^!//'
    exit 0
}

#-------------------------------------------------------------------------------
# Parse command line arguments
#-------------------------------------------------------------------------------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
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
            --base-url)
                BASE_URL="$2"
                shift 2
                ;;
            --timeout)
                TIMEOUT="$2"
                shift 2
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
            --list-models)
                LIST_MODELS=true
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
# List available models from Ollama
#-------------------------------------------------------------------------------
list_models_ollama() {
    log INFO "Fetching available models from ${BASE_URL}/api/tags..."

    local response
    local http_code

    response=$(curl -s -w "\n%{http_code}" --max-time "$TIMEOUT" "${BASE_URL}/api/tags" 2>/dev/null)
    http_code=$(echo "$response" | tail -n1)
    response=$(echo "$response" | sed '$d')

    if [[ "$http_code" != "200" ]]; then
        log ERROR "Failed to connect to Ollama API (HTTP $http_code)"
        log ERROR "Make sure Ollama is running at ${BASE_URL}"
        exit 1
    fi

    echo ""
    echo -e "${BOLD}Available models in Ollama:${NC}"
    echo "----------------------------------------"

    echo "$response" | jq -r '.models[]?.name // empty' | sort | while read -r model; do
        echo "  $model"
    done

    echo "----------------------------------------"
    echo ""
    echo "Copy the model names to your models.conf file (one per line)"
    exit 0
}

#-------------------------------------------------------------------------------
# Call Ollama API
#-------------------------------------------------------------------------------
call_ollama() {
    local model="$1"
    local prompt="$2"

    # Build JSON payload safely with jq
    # If MAX_TOKENS is 0, don't include num_predict (unlimited)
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
                    prompt: $prompt,
                    system: $system,
                    stream: false,
                    options: {
                        temperature: $temperature
                    }
                }')
        else
            payload=$(jq -n \
                --arg model "$model" \
                --arg prompt "$prompt" \
                --argjson temperature "$TEMPERATURE" \
                '{
                    model: $model,
                    prompt: $prompt,
                    stream: false,
                    options: {
                        temperature: $temperature
                    }
                }')
        fi
    else
        if [[ -n "$SYSTEM_PROMPT" ]]; then
            payload=$(jq -n \
                --arg model "$model" \
                --arg prompt "$prompt" \
                --arg system "$SYSTEM_PROMPT" \
                --argjson temperature "$TEMPERATURE" \
                --argjson num_predict "$MAX_TOKENS" \
                '{
                    model: $model,
                    prompt: $prompt,
                    system: $system,
                    stream: false,
                    options: {
                        temperature: $temperature,
                        num_predict: $num_predict
                    }
                }')
        else
            payload=$(jq -n \
                --arg model "$model" \
                --arg prompt "$prompt" \
                --argjson temperature "$TEMPERATURE" \
                --argjson num_predict "$MAX_TOKENS" \
                '{
                    model: $model,
                    prompt: $prompt,
                    stream: false,
                    options: {
                        temperature: $temperature,
                        num_predict: $num_predict
                    }
                }')
        fi
    fi

    # Make API call
    local response
    local http_code

    response=$(curl -s -w "\n%{http_code}" \
        --max-time "$TIMEOUT" \
        -H "Content-Type: application/json" \
        -d "$payload" \
        "${BASE_URL}/api/generate" 2>/dev/null)

    http_code=$(echo "$response" | tail -n1)
    response=$(echo "$response" | sed '$d')

    # Return response and http code
    echo "$response"
    echo "HTTP_CODE:$http_code"
}

#-------------------------------------------------------------------------------
# Parse Ollama response and extract metrics
#-------------------------------------------------------------------------------
parse_ollama_response() {
    local response="$1"

    # Check if response is valid JSON
    if ! echo "$response" | jq empty 2>/dev/null; then
        echo "ERROR:Invalid JSON response"
        return 1
    fi

    # Check for error in response
    local error
    error=$(echo "$response" | jq -r '.error // empty')
    if [[ -n "$error" ]]; then
        echo "ERROR:$error"
        return 1
    fi

    # Extract metrics (durations are in nanoseconds)
    local total_duration load_duration prompt_eval_count prompt_eval_duration eval_count eval_duration

    total_duration=$(echo "$response" | jq -r '.total_duration // empty')
    load_duration=$(echo "$response" | jq -r '.load_duration // 0')
    prompt_eval_count=$(echo "$response" | jq -r '.prompt_eval_count // 0')
    prompt_eval_duration=$(echo "$response" | jq -r '.prompt_eval_duration // 0')
    eval_count=$(echo "$response" | jq -r '.eval_count // empty')
    eval_duration=$(echo "$response" | jq -r '.eval_duration // 0')

    # Validate required fields
    if [[ -z "$total_duration" ]] || [[ -z "$eval_count" ]]; then
        echo "ERROR:Missing required metrics (total_duration or eval_count)"
        return 1
    fi

    # Convert nanoseconds to seconds and calculate tokens/s
    local total_s load_s prompt_eval_s eval_s prompt_tps completion_tps

    total_s=$(awk "BEGIN {printf \"%.6f\", $total_duration / 1000000000}")
    load_s=$(awk "BEGIN {printf \"%.6f\", $load_duration / 1000000000}")
    prompt_eval_s=$(awk "BEGIN {printf \"%.6f\", $prompt_eval_duration / 1000000000}")
    eval_s=$(awk "BEGIN {printf \"%.6f\", $eval_duration / 1000000000}")

    # Calculate tokens per second (avoid division by zero)
    if (( $(echo "$prompt_eval_s > 0" | bc -l) )); then
        prompt_tps=$(awk "BEGIN {printf \"%.2f\", $prompt_eval_count / $prompt_eval_s}")
    else
        prompt_tps="0.00"
    fi

    if (( $(echo "$eval_s > 0" | bc -l) )); then
        completion_tps=$(awk "BEGIN {printf \"%.2f\", $eval_count / $eval_s}")
    else
        completion_tps="0.00"
    fi

    # Output metrics
    echo "PROMPT_TOKENS:$prompt_eval_count"
    echo "COMPLETION_TOKENS:$eval_count"
    echo "PROMPT_TPS:$prompt_tps"
    echo "COMPLETION_TPS:$completion_tps"
    echo "LOAD_DURATION:$load_s"
    echo "PROMPT_EVAL_DURATION:$prompt_eval_s"
    echo "EVAL_DURATION:$eval_s"
    echo "TOTAL_DURATION:$total_s"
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
    api_output=$(call_ollama "$model" "$prompt")

    # Extract HTTP code and response
    local http_code response
    http_code=$(echo "$api_output" | grep "^HTTP_CODE:" | cut -d: -f2)
    response=$(echo "$api_output" | grep -v "^HTTP_CODE:")

    # Check HTTP status
    if [[ "$http_code" != "200" ]]; then
        local error_msg="HTTP error: $http_code"
        log ERROR "$error_msg (model: $model, prompt: $prompt_id)"
        write_csv_line "$OUTPUT_FILE" "$timestamp" "$model" "$prompt_id" "$run_type" "$run_index" \
            "$TEMPERATURE" "$MAX_TOKENS" "0" "0" "0" "0" "0" "0" "0" "0" "error" "$error_msg"
        ((TOTAL_ERRORS++))
        return 1
    fi

    # Parse response
    local metrics
    metrics=$(parse_ollama_response "$response")

    # Check for parsing error
    if echo "$metrics" | grep -q "^ERROR:"; then
        local error_msg
        error_msg=$(echo "$metrics" | grep "^ERROR:" | cut -d: -f2-)
        log ERROR "$error_msg (model: $model, prompt: $prompt_id)"
        write_csv_line "$OUTPUT_FILE" "$timestamp" "$model" "$prompt_id" "$run_type" "$run_index" \
            "$TEMPERATURE" "$MAX_TOKENS" "0" "0" "0" "0" "0" "0" "0" "0" "error" "$error_msg"
        ((TOTAL_ERRORS++))
        return 1
    fi

    # Extract metrics
    local prompt_tokens completion_tokens prompt_tps completion_tps
    local load_dur prompt_eval_dur eval_dur total_dur

    prompt_tokens=$(echo "$metrics" | grep "^PROMPT_TOKENS:" | cut -d: -f2)
    completion_tokens=$(echo "$metrics" | grep "^COMPLETION_TOKENS:" | cut -d: -f2)
    prompt_tps=$(echo "$metrics" | grep "^PROMPT_TPS:" | cut -d: -f2)
    completion_tps=$(echo "$metrics" | grep "^COMPLETION_TPS:" | cut -d: -f2)
    load_dur=$(echo "$metrics" | grep "^LOAD_DURATION:" | cut -d: -f2)
    prompt_eval_dur=$(echo "$metrics" | grep "^PROMPT_EVAL_DURATION:" | cut -d: -f2)
    eval_dur=$(echo "$metrics" | grep "^EVAL_DURATION:" | cut -d: -f2)
    total_dur=$(echo "$metrics" | grep "^TOTAL_DURATION:" | cut -d: -f2)

    # Save response to file (only for measured runs)
    if [[ "$run_type" == "measured" ]] && [[ -n "$SAVE_RESPONSES_DIR" ]]; then
        local response_text
        response_text=$(echo "$response" | jq -r '.response // empty')
        if [[ -n "$response_text" ]]; then
            save_response "$SAVE_RESPONSES_DIR" "$model" "$prompt_id" "$run_index" "$prompt" "$response_text"
        fi
    fi

    # Write success line
    write_csv_line "$OUTPUT_FILE" "$timestamp" "$model" "$prompt_id" "$run_type" "$run_index" \
        "$TEMPERATURE" "$MAX_TOKENS" "$prompt_tokens" "$completion_tokens" \
        "$prompt_tps" "$completion_tps" "$load_dur" "$prompt_eval_dur" \
        "$eval_dur" "$total_dur" "success" ""

    ((TOTAL_SUCCESS++))

    # Log brief result
    log OK "Completed: ${completion_tps} tok/s, ${total_dur}s total"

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

    log INFO "Starting Ollama benchmark"
    log INFO "Configuration:"
    log INFO "  Models file:  $MODELS_FILE"
    log INFO "  Prompts file: $PROMPTS_FILE"
    log INFO "  Output file:  $OUTPUT_FILE"
    log INFO "  Runs:         $NUM_RUNS (+ 1 warmup)"
    log INFO "  Temperature:  $TEMPERATURE"
    if [[ "$MAX_TOKENS" -eq 0 ]]; then
        log INFO "  Max tokens:   unlimited"
    else
        log INFO "  Max tokens:   $MAX_TOKENS"
    fi
    log INFO "  Base URL:     $BASE_URL"
    log INFO "  Timeout:      ${TIMEOUT}s"
    if [[ -n "$SYSTEM_PROMPT_FILE" ]]; then
        log INFO "  System prompt: $SYSTEM_PROMPT_FILE"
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
    local total_runs=$((model_count * prompt_count * (NUM_RUNS + 1)))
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

            # Warmup run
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

    if [[ "$LIST_MODELS" == "true" ]]; then
        list_models_ollama
    else
        run_benchmark
    fi
}

main "$@"
