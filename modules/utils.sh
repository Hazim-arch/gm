#!/bin/bash

# --- ANSI COLOR PALETTE ---
BOLD=$'\033[1m'
DIM=$'\033[2m'
RESET=$'\033[0m'

RED=$'\033[31m'
GREEN=$'\033[32m'
YELLOW=$'\033[33m'
BLUE=$'\033[34m'
MAGENTA=$'\033[35m'
CYAN=$'\033[36m'
WHITE=$'\033[37m'

B_RED=$'\033[1;31m'
B_GREEN=$'\033[1;32m'
B_YELLOW=$'\033[1;33m'
B_BLUE=$'\033[1;34m'
B_MAGENTA=$'\033[1;35m'
B_CYAN=$'\033[1;36m'

# Badges
INPUT="${B_GREEN}[+]${RESET}"
INFO="${B_CYAN}[*]${RESET}"
WARN="${B_YELLOW}[!]${RESET}"
ERROR="${B_RED}[!]${RESET}"

# Storage paths
CONFIG_DIR="$HOME/.config/gm"
ACCOUNTS_FILE="$CONFIG_DIR/accounts.conf"
REPOS_FILE="$CONFIG_DIR/repos.conf"
SSH_DIR="$HOME/.ssh"

mkdir -p "$CONFIG_DIR" "$SSH_DIR"
touch "$ACCOUNTS_FILE" "$REPOS_FILE"

edit_distance() {
    local s1="$1" s2="$2"
    local len1=${#s1} len2=${#s2}
    local -a d
    local i j cost

    for ((i = 0; i <= len1; i++)); do d[i * (len2 + 1)]=$i; done
    for ((j = 0; j <= len2; j++)); do d[j]=$j; done

    for ((i = 1; i <= len1; i++)); do
        for ((j = 1; j <= len2; j++)); do
            [[ "${s1:i-1:1}" == "${s2:j-1:1}" ]] && cost=0 || cost=1
            local del=$(( d[(i - 1) * (len2 + 1) + j] + 1 ))
            local ins=$(( d[i * (len2 + 1) + (j - 1)] + 1 ))
            local sub=$(( d[(i - 1) * (len2 + 1) + (j - 1)] + cost ))

            local min=$del
            (( ins < min )) && min=$ins
            (( sub < min )) && min=$sub
            d[i * (len2 + 1) + j]=$min
        done
    done
    echo "${d[len1 * (len2 + 1) + len2]}"
}

invalid() {
    local bad_arg="$1"
    local prefix="$2"
    shift 2

    local best_match=""
    local best_dist=999

    for candidate in "$@"; do
        if [[ "$candidate" == "$bad_arg"* ]]; then
            best_match="$candidate"
            best_dist=1
            break
        fi

        local dist
        dist=$(edit_distance "$bad_arg" "$candidate")
        if (( dist < best_dist )); then
            best_dist=$dist
            best_match="$candidate"
        fi
    done

    if [[ -n "$best_match" && $best_dist -le 4 ]]; then
        local full_cmd="${prefix:+$prefix }$best_match"
        echo -e "$ERROR ${B_RED}'$bad_arg'${RESET} is an invalid option. Did you mean ${B_CYAN}'$full_cmd'${RESET}?"
    else
        echo -e "$ERROR ${B_RED}'$bad_arg'${RESET} is an invalid option."
    fi
    exit 1
}

help() {
  echo -e "
  ${B_CYAN}GM (Git Manager)${RESET} ${DIM}- Team & Multi-Account Git Tool${RESET}
  ${BOLD}usage:${RESET} ${CYAN}gm${RESET} ${YELLOW}<command>${RESET} ${DIM}[subcommand] [args]${RESET}
  
  ${B_GREEN}create commands:${RESET}
    ${GREEN}create account${RESET} ${DIM}[profile] [name] [email]${RESET}   create a user profile & SSH key
    ${GREEN}create branch${RESET} ${DIM}<name>${RESET}                      create & switch to a new branch
    ${GREEN}create repo${RESET} ${DIM}<name> [remote-url]${RESET}           create a new Git repo & register it

  ${B_RED}remove commands (alias: rm):${RESET}
    ${RED}remove account${RESET} ${DIM}<profile>${RESET}                  delete a user profile & its GM SSH key
    ${RED}remove branch${RESET} ${DIM}<name|--all>${RESET}                delete a branch (or all non-active branches)
    ${RED}remove repo${RESET} ${DIM}<name-or-path>${RESET}                untrack repo & optionally delete folder

  ${B_BLUE}list commands:${RESET}
    ${BLUE}ls source${RESET}                                 show current remote origin URL & visibility
    ${BLUE}ls users${RESET}                                  list all saved GM user profiles
    ${BLUE}ls branches${RESET}                               list branches with visibility & latest msg
    ${BLUE}ls repos${RESET}                                  list repos with visibility & latest msg
    ${BLUE}ls status${RESET}                                 compact repo status & active user
    ${BLUE}ls full${RESET}                                   tree view of branch, repo & Level 1 files
    ${BLUE}ls ignored${RESET}                                list all git-ignored files & folders

  ${B_YELLOW}change commands:${RESET}
    ${YELLOW}change source${RESET} ${DIM}<url>${RESET}                         set or update origin remote URL
    ${YELLOW}change user${RESET} ${DIM}<new-name>${RESET}                    update active user's Git display name
    ${YELLOW}change branch${RESET} ${DIM}<new-name>${RESET}                  rename the current Git branch
    ${YELLOW}change repo${RESET} ${DIM}<url-or-folder>${RESET}               update origin remote URL or rename folder
    ${YELLOW}change msg${RESET} ${DIM}[file] <new-message>${RESET}           update latest commit msg or commit a file

  ${B_CYAN}clone commands:${RESET}
    ${CYAN}clone repo${RESET} ${DIM}<url> [folder] [branch]${RESET}        clone a repository & register it
    ${CYAN}clone branch${RESET} ${DIM}<name> [url] [folder]${RESET}        checkout a branch or clone onto a branch
    ${CYAN}clone user${RESET} ${DIM}<source> <new-profile>${RESET}          clone an existing GM user profile

    ${B_BLUE}collaboration & project commands:${RESET}
        ${BLUE}library${RESET} ${DIM}[list|add <pkg>]${RESET}            inspect or install project libraries
        ${BLUE}project${RESET} ${DIM}[info|boards]${RESET}               show project summary or boards
        ${BLUE}wiki${RESET} ${DIM}[status|url|clone [dir]]${RESET}      inspect or clone repository wiki
        ${BLUE}issues${RESET} ${DIM}[list|create|close]${RESET}          manage repository issues via gh
        ${BLUE}pulls${RESET} ${DIM}[list|create|checkout|merge]${RESET}  manage pull requests via gh
        ${BLUE}analytics${RESET} ${DIM}["7 days ago"]${RESET}            show push/commit & activity stats

  ${B_MAGENTA}account & workflow commands:${RESET}
    ${MAGENTA}switch${RESET} ${DIM}<profile>${RESET}                          switch active GM profile & SSH key
    ${MAGENTA}current${RESET}                                   show active Git user, email & SSH key
    ${MAGENTA}sync${RESET}                                      import existing Git users into GM
    ${MAGENTA}save${RESET} ${DIM}[message]${RESET}                            stage all & commit with active profile
    ${MAGENTA}push${RESET}                                      safe push (auto-sets upstream)
    ${MAGENTA}pull${RESET}                                      pull latest changes with rebase
    ${MAGENTA}undo${RESET}                                      undo last commit (keeps changes staged)
    ${MAGENTA}log${RESET} ${DIM}[count]${RESET}                               clean visual commit graph
    ${MAGENTA}doctor${RESET}                                    run automatic checks & fix hints
    ${MAGENTA}help${RESET}                                      show help message"
}