#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

# Load modules
source "$SCRIPT_DIR/modules/utils.sh"
source "$SCRIPT_DIR/modules/accounting.sh"

# --- INTERNAL GIT HELPERS ---

require_git_repo() {
    if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        echo -e "$ERROR You are not inside a Git repository."
        exit 1
    fi
}

show_active_identity() {
    local name email
    name=$(git config user.name)
    email=$(git config user.email)
    echo -e "$INFO Acting as: ${BOLD}${name:-Unset}${RESET} <${email:-Unset}>"
}

get_repo_visibility() {
    local remote_url="$1"
    if [[ -z "$remote_url" || "$remote_url" == "local-only" ]]; then
        echo "${DIM}[local]${RESET}"
        return
    fi

    if command -v gh >/dev/null 2>&1 && [[ "$remote_url" == *"github.com"* ]]; then
        local vis
        vis=$(gh repo view "$remote_url" --json visibility -q .visibility 2>/dev/null)
        if [[ "$vis" == "PRIVATE" ]]; then
            echo "${B_YELLOW}[private]${RESET}"
            return
        elif [[ "$vis" == "PUBLIC" ]]; then
            echo "${B_GREEN}[public]${RESET}"
            return
        fi
    fi

    local probe_url="$remote_url"
    if [[ "$probe_url" =~ ^git@([^:]+):(.+)$ ]]; then
        probe_url="https://${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
    fi

    if [[ "$probe_url" == https://* ]]; then
        if GIT_TERMINAL_PROMPT=0 git ls-remote "$probe_url" HEAD >/dev/null 2>&1; then
            echo "${B_GREEN}[public]${RESET}"
        else
            echo "${B_YELLOW}[private]${RESET}"
        fi
    else
        echo "${DIM}[remote]${RESET}"
    fi
}

register_repo() {
    local repo_path="$1"
    local remote_url="$2"

    local tmp_file
    tmp_file=$(mktemp)
    grep -v "^${repo_path}|" "$REPOS_FILE" > "$tmp_file"
    echo "${repo_path}|${remote_url}" >> "$tmp_file"
    mv "$tmp_file" "$REPOS_FILE"
}

# --- CREATE FUNCTIONS ---

create-branch() {
    require_git_repo
    local branch_name="$1"

    [[ -z "$branch_name" ]] && read -rp "$INPUT Enter new branch name: " branch_name
    [[ -z "$branch_name" ]] && { echo -e "$ERROR Branch name cannot be empty."; exit 1; }

    if git show-ref --verify --quiet "refs/heads/$branch_name"; then
        echo -e "$ERROR Branch '$branch_name' already exists."
        exit 1
    fi

    git checkout -b "$branch_name"
    echo -e "$INPUT Created and switched to branch '${BOLD}$branch_name${RESET}'."
}

create-repo() {
    local repo_name="$1"
    local remote_url="$2"

    [[ -z "$repo_name" ]] && read -rp "$INPUT Enter new repository folder name (or '.' for current dir): " repo_name
    [[ -z "$repo_name" ]] && { echo -e "$ERROR Repository name cannot be empty."; exit 1; }

    local target_dir
    if [[ "$repo_name" == "." ]]; then
        target_dir="$(pwd)"
    else
        mkdir -p "$repo_name"
        target_dir="$(cd "$repo_name" && pwd)"
    fi

    git -C "$target_dir" init -b main >/dev/null
    show_active_identity

    if [[ -n "$remote_url" ]]; then
        if git -C "$target_dir" remote get-url origin >/dev/null 2>&1; then
            git -C "$target_dir" remote set-url origin "$remote_url"
        else
            git -C "$target_dir" remote add origin "$remote_url"
        fi
        echo -e "$INPUT Set remote origin: $remote_url"
    fi

    register_repo "$target_dir" "${remote_url:-local-only}"
    echo -e "$INPUT Initialized repository at '${BOLD}$target_dir${RESET}'."
}

# --- REMOVE FUNCTIONS ---

remove-branch() {
    require_git_repo
    local branch_name="$1"

    if [[ "$branch_name" == "--all" || "$branch_name" == "-a" ]]; then
        local current_branch
        current_branch=$(git symbolic-ref --short HEAD 2>/dev/null)
        local -a other_branches=()

        while IFS= read -r b; do
            [[ -n "$b" && "$b" != "$current_branch" ]] && other_branches+=("$b")
        done < <(git branch --format='%(refname:short)')

        if (( ${#other_branches[@]} == 0 )); then
            echo -e "$INFO No other local branches to remove (only '$current_branch' exists)."
            return
        fi

        echo -e "$WARN The following local branches will be deleted:"
        for b in "${other_branches[@]}"; do
            echo -e "  ${RED}- $b${RESET}"
        done

        read -rp "$WARN Permanently delete all ${#other_branches[@]} branch(es)? [y/N]: " confirm
        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            echo -e "$INFO Cancelled."
            return
        fi

        for b in "${other_branches[@]}"; do
            git branch -D "$b" >/dev/null
            echo -e "$INPUT Removed branch '${BOLD}$b${RESET}'."
        done
        return
    fi

    [[ -z "$branch_name" ]] && read -rp "$INPUT Enter branch name to remove: " branch_name
    [[ -z "$branch_name" ]] && { echo -e "$ERROR Branch name cannot be empty."; exit 1; }

    local current_branch
    current_branch=$(git symbolic-ref --short HEAD 2>/dev/null)

    if [[ "$branch_name" == "$current_branch" ]]; then
        echo -e "$ERROR Cannot delete active branch '$branch_name'. Switch to another branch first."
        exit 1
    fi

    if ! git show-ref --verify --quiet "refs/heads/$branch_name"; then
        echo -e "$ERROR Local branch '$branch_name' does not exist."
        exit 1
    fi

    if ! git branch -d "$branch_name" 2>/dev/null; then
        read -rp "$WARN Branch '$branch_name' has unmerged commits. Force delete? [y/N]: " confirm
        if [[ "$confirm" =~ ^[Yy]$ ]]; then
            git branch -D "$branch_name"
        else
            echo -e "$INFO Cancelled."
            exit 0
        fi
    fi

    echo -e "$INPUT Removed branch '${BOLD}$branch_name${RESET}'."
}

remove-repo() {
    local target="$1"

    if [[ -z "$target" ]]; then
        if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
            target=$(git rev-parse --show-toplevel)
        else
            read -rp "$INPUT Enter repository name or path to remove: " target
        fi
    fi

    [[ -z "$target" ]] && { echo -e "$ERROR Repository name or path cannot be empty."; exit 1; }

    local resolved_path=""
    if [[ -d "$target" ]]; then
        resolved_path="$(cd "$target" && pwd)"
    else
        resolved_path=$(grep -E "/${target}\|" "$REPOS_FILE" | head -n 1 | cut -d'|' -f1)
    fi

    if [[ -z "$resolved_path" ]]; then
        echo -e "$ERROR Repository '$target' not found on disk or in GM registry."
        exit 1
    fi

    local tmp_file
    tmp_file=$(mktemp)
    grep -v "^${resolved_path}|" "$REPOS_FILE" > "$tmp_file"
    mv "$tmp_file" "$REPOS_FILE"
    echo -e "$INPUT Untracked '${BOLD}$resolved_path${RESET}' from GM."

    read -rp "$WARN Also delete the repository folder from disk? [y/N]: " del_disk
    if [[ "$del_disk" =~ ^[Yy]$ ]]; then
        rm -rf "$resolved_path"
        echo -e "$INPUT Deleted folder '$resolved_path' from disk."
    fi
}

# --- LS FUNCTIONS ---

ls-source() {
    require_git_repo
    local url
    url=$(git remote get-url origin 2>/dev/null)
    if [[ -z "$url" ]]; then
        echo -e "$WARN No remote source ('origin') set. Run: ${B_CYAN}gm change source <url>${RESET}"
        return
    fi
    local vis_tag
    vis_tag=$(get_repo_visibility "$url")
    echo -e "$INFO Source (origin): ${BOLD}$url${RESET} $vis_tag"
}

ls-branches() {
    require_git_repo
    local remote_url vis_tag
    remote_url=$(git remote get-url origin 2>/dev/null)
    vis_tag=$(get_repo_visibility "$remote_url")

    echo -e "\n${BOLD}Git Branches${RESET} ${vis_tag}:"
    while IFS='|' read -r marker branch hash subject rel_time upstream; do
        local b_color="$WHITE"
        local prefix="  "
        if [[ "$marker" == "*" ]]; then
            b_color="$B_GREEN"
            prefix="${B_GREEN}* ${RESET}"
        fi

        local branch_vis="${DIM}[local]${RESET}"
        if [[ -n "$upstream" ]]; then
            branch_vis="$vis_tag"
        fi

        echo -e "  ${prefix}${b_color}${branch}${RESET} ${branch_vis} ${DIM}(${hash} • ${rel_time})${RESET}"
        echo -e "      ${DIM}└─ latest:${RESET} ${subject}"
    done < <(git for-each-ref --sort=-committerdate refs/heads/ \
        --format='%(HEAD)|%(refname:short)|%(objectname:short)|%(contents:subject)|%(committerdate:relative)|%(upstream:short)')
    echo ""
}

ls-repos() {
    if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        local top_dir remote
        top_dir=$(git rev-parse --show-toplevel)
        remote=$(git remote get-url origin 2>/dev/null || echo "local-only")
        register_repo "$top_dir" "$remote"
    fi

    if [[ ! -s "$REPOS_FILE" ]]; then
        echo -e "$INFO No repositories tracked yet. Run 'gm create repo <name>' first."
        return
    fi

    local current_top=""
    git rev-parse --is-inside-work-tree >/dev/null 2>&1 && current_top=$(git rev-parse --show-toplevel)

    echo -e "\n${BOLD}Tracked GM Repositories:${RESET}"
    while IFS='|' read -r repo_path remote_url; do
        [[ -z "$repo_path" || ! -d "$repo_path" ]] && continue
        local name vis_tag last_msg
        name=$(basename "$repo_path")
        vis_tag=$(get_repo_visibility "$remote_url")
        last_msg=$(git -C "$repo_path" log -1 --format='%h - %s (%cr)' 2>/dev/null || echo "no commits yet")

        if [[ "$repo_path" == "$current_top" ]]; then
            echo -e "  ${B_GREEN}* ${name}${RESET} ${vis_tag} ${DIM}(${repo_path})${RESET}"
        else
            echo -e "    ${B_CYAN}${name}${RESET} ${vis_tag} ${DIM}(${repo_path})${RESET}"
        fi
        echo -e "      ${DIM}├─ remote:${RESET} ${remote_url}"
        echo -e "      ${DIM}└─ latest:${RESET} ${last_msg}"
    done < "$REPOS_FILE"
    echo ""
}

ls-full() {
    require_git_repo

    local branch remote repo_name top_dir push_state
    top_dir=$(git rev-parse --show-toplevel)
    repo_name=$(basename "$top_dir")
    branch=$(git symbolic-ref --short HEAD 2>/dev/null || echo "detached-HEAD")
    remote=$(git remote get-url origin 2>/dev/null)

    if git rev-parse --abbrev-ref --symbolic-full-name "@{u}" >/dev/null 2>&1; then
        push_state="${B_GREEN}(pushed)${RESET}"
    else
        push_state="${B_YELLOW}(local only)${RESET}"
    fi

    echo -e ""
    echo -e "${B_GREEN}${branch}${RESET} ${push_state}"
    echo -e "     ${DIM}|${RESET}"
    if [[ -n "$remote" ]]; then
        echo -e "     ${DIM}|--${RESET} ${B_CYAN}${repo_name}${RESET} ${DIM}(${remote})${RESET}"
    else
        echo -e "     ${DIM}|--${RESET} ${B_CYAN}${repo_name}${RESET} ${DIM}(no remote)${RESET}"
    fi

    local -a items=()
    if git rev-parse --verify HEAD >/dev/null 2>&1; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && items+=("$line")
        done < <(git ls-tree --name-only HEAD)
    else
        while IFS= read -r line; do
            [[ -n "$line" ]] && items+=("$line")
        done < <(ls -1A "$top_dir" | grep -v '^\.git$')
    fi

    local total=${#items[@]}
    if (( total > 0 )); then
        echo -e "             ${DIM}|${RESET}"
        local i=0
        for item in "${items[@]}"; do
            ((i++))
            local display="$item"
            [[ -d "$top_dir/$item" ]] && display="${B_BLUE}${item}/${RESET}"

            if (( i == total )); then
                echo -e "             ${DIM}└──${RESET} ${display}"
            else
                echo -e "             ${DIM}├──${RESET} ${display}"
            fi
        done
    else
        echo -e "             ${DIM}└── (empty repository)${RESET}"
    fi
    echo -e ""
}

ls-ignored() {
    require_git_repo
    local -a ignored_items=()
    while IFS= read -r line; do
        [[ -n "$line" ]] && ignored_items+=("${line#!! }")
    done < <(git status --ignored -s | grep '^!! ')

    if (( ${#ignored_items[@]} == 0 )); then
        echo -e "$INFO No ignored files or directories in this repository."
        return
    fi

    echo -e "\n${BOLD}Git-Ignored Files & Directories:${RESET}"
    for item in "${ignored_items[@]}"; do
        echo -e "  ${DIM}• ${item}${RESET}"
    done
    echo ""
}

ls-status() {
    require_git_repo
    show_active_identity
    git status -sb
}

# --- CHANGE FUNCTIONS ---

change-branch() {
    require_git_repo
    local new_name="$1"
    local old_name

    old_name=$(git symbolic-ref --short HEAD 2>/dev/null)
    if [[ -z "$old_name" ]]; then
        echo -e "$ERROR You are in a detached HEAD state. Checkout a branch first."
        exit 1
    fi

    [[ -z "$new_name" ]] && read -rp "$INPUT Rename branch '$old_name' to: " new_name
    [[ -z "$new_name" ]] && { echo -e "$ERROR New branch name cannot be empty."; exit 1; }

    if git show-ref --verify --quiet "refs/heads/$new_name"; then
        echo -e "$ERROR Branch '$new_name' already exists."
        exit 1
    fi

    git branch -m "$new_name"
    echo -e "$INPUT Renamed branch '${BOLD}$old_name${RESET}' -> '${BOLD}$new_name${RESET}'."
}

change-repo() {
    require_git_repo
    local target="$1"

    [[ -z "$target" ]] && read -rp "$INPUT Enter new remote origin URL (or new local folder name): " target
    [[ -z "$target" ]] && { echo -e "$ERROR Repository target cannot be empty."; exit 1; }

    local top_dir
    top_dir=$(git rev-parse --show-toplevel)

    if [[ "$target" == http* || "$target" == git@* || "$target" == ssh://* ]]; then
        if git remote get-url origin >/dev/null 2>&1; then
            git remote set-url origin "$target"
        else
            git remote add origin "$target"
        fi

        register_repo "$top_dir" "$target"
        echo -e "$INPUT Updated repository remote origin to '${BOLD}$target${RESET}'."
    else
        local parent_dir new_path remote
        parent_dir=$(dirname "$top_dir")
        new_path="$parent_dir/$target"

        if [[ -e "$new_path" ]]; then
            echo -e "$ERROR Destination '$new_path' already exists."
            exit 1
        fi

        remote=$(git remote get-url origin 2>/dev/null || echo "local-only")
        mv "$top_dir" "$new_path"

        local tmp_file
        tmp_file=$(mktemp)
        grep -v "^${top_dir}|" "$REPOS_FILE" > "$tmp_file"
        echo "${new_path}|${remote}" >> "$tmp_file"
        mv "$tmp_file" "$REPOS_FILE"

        echo -e "$INPUT Renamed repository folder to '${BOLD}$new_path${RESET}'."
        echo -e "$WARN Run: cd \"$new_path\""
    fi
}

change-msg() {
    require_git_repo

    if [[ -n "$1" && -e "$1" ]]; then
        local target_file="$1"
        shift
        local new_msg="$*"

        if [[ -z "$new_msg" ]]; then
            read -rp "$INPUT Enter commit message for '$target_file': " new_msg
        fi
        [[ -z "$new_msg" ]] && { echo -e "$ERROR Commit message cannot be empty."; exit 1; }

        git add "$target_file"
        if git rev-parse --verify HEAD >/dev/null 2>&1; then
            read -rp "$WARN Amend last commit with '$target_file' or create a new commit? [a/N]: " mode
            if [[ "$mode" =~ ^[Aa]$ ]]; then
                git commit --amend -m "$new_msg"
                echo -e "$INPUT Amended commit with '${BOLD}$target_file${RESET}' and updated message."
            else
                git commit -m "$new_msg"
                echo -e "$INPUT Committed '${BOLD}$target_file${RESET}' with new message."
            fi
        else
            git commit -m "$new_msg"
            echo -e "$INPUT Committed '${BOLD}$target_file${RESET}'."
        fi
        return
    fi

    if ! git rev-parse --verify HEAD >/dev/null 2>&1; then
        echo -e "$ERROR No commits exist yet in this repository to modify."
        exit 1
    fi

    local old_msg new_msg="$*"
    old_msg=$(git log -1 --format='%s')
    echo -e "$INFO Current latest commit: ${DIM}\"$old_msg\"${RESET}"

    if [[ -z "$new_msg" ]]; then
        read -rp "$INPUT Enter new commit message: " new_msg
    fi
    [[ -z "$new_msg" ]] && { echo -e "$ERROR Commit message cannot be empty."; exit 1; }

    git commit --amend -m "$new_msg"
    echo -e "$INPUT Updated commit message to '${BOLD}$new_msg${RESET}'."
}

# --- DIRECT GIT WORKFLOWS ---
gm-doctor() {
    echo -e "\n${BOLD}GM Automatic Troubleshooter${RESET}"
    local issues=0

    # 1. Check active identity
    local name email ssh_cmd
    name=$(git config user.name)
    email=$(git config user.email)
    ssh_cmd=$(git config core.sshCommand)

    if [[ -z "$name" || -z "$email" ]]; then
        echo -e "  ${B_RED}[FAIL]${RESET} Git user.name or user.email is unset."
        echo -e "         ${DIM}Fix: run 'gm switch <profile>' or 'gm create account'${RESET}"
        ((issues++))
    else
        echo -e "  ${B_GREEN}[OK]${RESET}   Identity: $name <$email>"
    fi

    # 2. Check SSH key if configured
    if [[ -n "$ssh_cmd" ]]; then
        local key_file
        key_file=$(echo "$ssh_cmd" | sed -n 's/.*-i \([^ ]*\).*/\1/p')
        if [[ -n "$key_file" && ! -f "$key_file" ]]; then
            echo -e "  ${B_RED}[FAIL]${RESET} Configured SSH key missing: $key_file"
            echo -e "         ${DIM}Fix: run 'gm switch <profile>' or recreate account${RESET}"
            ((issues++))
        else
            echo -e "  ${B_GREEN}[OK]${RESET}   SSH key file exists: ${key_file:-default}"
        fi
    fi

    # 3. Check if inside a Git repository
    if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        echo -e "  ${B_YELLOW}[WARN]${RESET} Not inside a Git repository."
        echo -e "         ${DIM}Fix: cd into a repo or run 'gm create repo .'${RESET}"
        echo ""
        return
    fi
    echo -e "  ${B_GREEN}[OK]${RESET}   Inside Git repo: $(git rev-parse --show-toplevel)"

    # 4. Check for at least one commit
    if ! git rev-parse --verify HEAD >/dev/null 2>&1; then
        echo -e "  ${B_RED}[FAIL]${RESET} Repository has no commits yet."
        echo -e "         ${DIM}Fix: run 'gm save \"initial commit\"' before pushing${RESET}"
        ((issues++))
    else
        local branch
        branch=$(git symbolic-ref --short HEAD 2>/dev/null || echo "detached-HEAD")
        echo -e "  ${B_GREEN}[OK]${RESET}   Active branch: $branch"
    fi

    # 5. Check remote 'origin'
    local remote_url
    remote_url=$(git remote get-url origin 2>/dev/null)
    if [[ -z "$remote_url" ]]; then
        echo -e "  ${B_RED}[FAIL]${RESET} Remote 'origin' is not set."
        echo -e "         ${DIM}Fix: copy your repo URL from GitHub and run:${RESET}"
        echo -e "         ${CYAN}gm change repo <your-repo-url>${RESET}"
        ((issues++))
    else
        echo -e "  ${B_GREEN}[OK]${RESET}   Remote origin: $remote_url"
        # 6. Probe remote reachability/auth
        if ! GIT_TERMINAL_PROMPT=0 git ls-remote "$remote_url" HEAD >/dev/null 2>&1; then
            echo -e "  ${B_RED}[FAIL]${RESET} Cannot reach or authenticate with '$remote_url'."
            echo -e "         ${DIM}Fix: verify repo exists on GitHub, URL is right, or SSH key is added${RESET}"
            ((issues++))
        else
            echo -e "  ${B_GREEN}[OK]${RESET}   Remote connection & auth verified."
        fi
    fi

    echo ""
    if (( issues == 0 )); then
        echo -e "$INPUT No issues found! Everything looks ready.\n"
    else
        echo -e "$WARN Found $issues issue(s). Apply the suggested fixes above.\n"
    fi
}

gm-sync() {
    echo -e "$INFO Scanning Git configurations and repository history for users..."
    local added=0
    local found_entries=()

    local cfg_name cfg_email
    cfg_name=$(git config user.name)
    cfg_email=$(git config user.email)
    [[ -n "$cfg_name" && -n "$cfg_email" ]] && found_entries+=("${cfg_name}|${cfg_email}")

    if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && found_entries+=("$line")
        done < <(git log --format='%an|%ae' 2>/dev/null | sort -u)
    fi

    if [[ ${#found_entries[@]} -eq 0 ]]; then
        echo -e "$WARN No Git users found in config or commit history."
        return
    fi

    for entry in "${found_entries[@]}"; do
        IFS='|' read -r name email <<< "$entry"
        grep -q "|${email}|" "$ACCOUNTS_FILE" && continue

        local base_profile profile counter
        base_profile=$(echo "$name" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed 's/^-//;s/-$//')
        [[ -z "$base_profile" ]] && base_profile="user"
        profile="$base_profile"
        counter=1

        while grep -q "^${profile}|" "$ACCOUNTS_FILE"; do
            profile="${base_profile}-${counter}"
            ((counter++))
        done

        local key_path=""
        if [[ -f "$SSH_DIR/id_ed25519" ]]; then
            key_path="$SSH_DIR/id_ed25519"
        elif [[ -f "$SSH_DIR/id_rsa" ]]; then
            key_path="$SSH_DIR/id_rsa"
        fi

        echo "${profile}|${name}|${email}|${key_path}" >> "$ACCOUNTS_FILE"
        echo -e "$INPUT Imported profile '${BOLD}$profile${RESET}' -> $name <$email>"
        ((added++))
    done

    if [[ $added -eq 0 ]]; then
        echo -e "$INFO All discovered Git users are already synced in GM."
    else
        echo -e "$INPUT Synced $added new user(s) into GM. Run 'gm ls users' to view them."
    fi
}

gm-save() {
    require_git_repo
    show_active_identity

    local msg="$*"
    [[ -z "$msg" ]] && read -rp "$INPUT Enter commit message: " msg
    [[ -z "$msg" ]] && { echo -e "$ERROR Commit message cannot be empty."; exit 1; }

    git add -A
    git commit -m "$msg"
}

gm-push() {
    require_git_repo
    show_active_identity

    if ! git rev-parse --verify HEAD >/dev/null 2>&1; then
        echo -e "$ERROR Nothing to push—no commits exist yet."
        echo -e "$INFO Auto-fix: run ${B_CYAN}gm save \"initial commit\"${RESET} first."
        exit 1
    fi

    if ! git remote get-url origin >/dev/null 2>&1; then
        echo -e "$ERROR Remote 'origin' is not configured for this repo."
        echo -e "$INFO Auto-fix: run ${B_CYAN}gm change repo <repo-url>${RESET} (or run ${B_CYAN}gm doctor${RESET})."
        exit 1
    fi

    local branch
    branch=$(git symbolic-ref --short HEAD 2>/dev/null)
    [[ -z "$branch" ]] && { echo -e "$ERROR Cannot push from a detached HEAD."; exit 1; }

    if git rev-parse --abbrev-ref --symbolic-full-name "@{u}" >/dev/null 2>&1; then
        git push "$@" || { echo -e "$WARN Push failed. Run ${B_CYAN}gm doctor${RESET} to diagnose."; exit 1; }
    else
        echo -e "$INFO Publishing new branch '$branch' to origin..."
        git push -u origin "$branch" || { echo -e "$WARN Push failed. Run ${B_CYAN}gm doctor${RESET} to diagnose."; exit 1; }
    fi
}

gm-pull() {
    require_git_repo
    show_active_identity
    git pull --rebase "$@"
}

gm-undo() {
    require_git_repo
    local commit_count
    commit_count=$(git rev-list --count HEAD 2>/dev/null || echo 0)

    if (( commit_count <= 1 )); then
        echo -e "$WARN Cannot soft-reset the initial commit (no parent commit exists)."
        exit 1
    fi

    git reset --soft HEAD~1
    echo -e "$INPUT Last commit undone. Your file changes remain staged."
}

gm-log() {
    require_git_repo
    git log --graph --abbrev-commit --decorate \
        --format=format:'%C(bold blue)%h%C(reset) - %C(bold green)(%ar)%C(reset) %C(white)%s%C(reset) %C(dim white)- %an%C(reset)%C(auto)%d%C(reset)' \
        -n "${1:-15}"
}

# --- SUBCOMMAND ROUTERS ---

create() {
    case "$1" in
        account|user)
            shift
            create-account "$@"
            ;;
        branch)
            shift
            create-branch "$@"
            ;;
        repo)
            shift
            create-repo "$@"
            ;;
        "")
            echo -e "$ERROR Missing subcommand for 'create'."
            help
            ;;
        *)
            invalid "$1" "gm create" account user branch repo
            ;;
    esac
}

remove-router() {
    case "$1" in
        account|user)
            shift
            remove-account "$@"
            ;;
        branch)
            shift
            remove-branch "$@"
            ;;
        repo)
            shift
            remove-repo "$@"
            ;;
        "")
            echo -e "$ERROR Missing subcommand for 'remove'."
            help
            ;;
        *)
            invalid "$1" "gm remove" account user branch repo
            ;;
    esac
}

ls-router() {
    case "$1" in
        source|origin)
            shift
            ls-source "$@"
            ;;
        users|user)
            shift
            ls-users "$@"
            ;;
        branches|branch)
            shift
            ls-branches "$@"
            ;;
        repos|repo)
            shift
            ls-repos "$@"
            ;;
        status)
            shift
            ls-status "$@"
            ;;
        full)
            shift
            ls-full "$@"
            ;;
        ignored|ignore)
            shift
            ls-ignored "$@"
            ;;
        "")
            echo -e "$ERROR Missing subcommand for 'ls'."
            help
            ;;
        *)
            invalid "$1" "gm ls" users branches repos status full ignored
            ;;
    esac
}

change-source() {
    require_git_repo
    local url="$1"
    [[ -z "$url" ]] && read -rp "$INPUT Enter remote source URL: " url
    [[ -z "$url" ]] && { echo -e "$ERROR Source URL cannot be empty."; exit 1; }
    change-repo "$url"
}

change-router() {
    case "$1" in
        user|account)
            shift
            change-user "$@"
            ;;
        branch)
            shift
            change-branch "$@"
            ;;
        repo)
            shift
            change-repo "$@"
            ;;
        msg|message)
            shift
            change-msg "$@"
            ;;
        source|origin)
            shift
            change-source "$@"
            ;;
        "")
            echo -e "$ERROR Missing subcommand for 'change'."
            help
            ;;
        *)
            invalid "$1" "gm change" user branch repo msg
            ;;
    esac
}

# --- CLONE FUNTIONS ---
clone-repo() {
    local url="$1"
    local dest="$2"
    local branch="$3"

    [[ -z "$url" ]] && read -rp "$INPUT Enter repository URL to clone: " url
    [[ -z "$url" ]] && { echo -e "$ERROR Repository URL cannot be empty."; exit 1; }

    local -a cmd=(git clone)
    [[ -n "$branch" ]] && cmd+=(-b "$branch")
    cmd+=("$url")
    [[ -n "$dest" ]] && cmd+=("$dest")

    "${cmd[@]}" || exit 1

    local target_dir
    if [[ -n "$dest" ]]; then
        target_dir="$(cd "$dest" && pwd)"
    else
        local repo_name
        repo_name=$(basename "$url" .git)
        target_dir="$(cd "$repo_name" && pwd)"
    fi

    register_repo "$target_dir" "$url"
    echo -e "$INPUT Cloned and registered '${BOLD}$target_dir${RESET}'."
}

clone-branch() {
    local branch_name="$1"
    local url_or_dest="$2"

    [[ -z "$branch_name" ]] && read -rp "$INPUT Enter branch name to clone/checkout: " branch_name
    [[ -z "$branch_name" ]] && { echo -e "$ERROR Branch name cannot be empty."; exit 1; }

    # If a remote URL is given, clone that repo directly onto the branch
    if [[ "$url_or_dest" == http* || "$url_or_dest" == git@* || "$url_or_dest" == ssh://* ]]; then
        clone-repo "$url_or_dest" "$3" "$branch_name"
        return
    fi

    # Otherwise fetch & check out the branch inside the current Git repo
    require_git_repo
    git fetch origin || exit 1

    if git show-ref --verify --quiet "refs/heads/$branch_name"; then
        git checkout "$branch_name"
    else
        git checkout -b "$branch_name" --track "origin/$branch_name" || exit 1
    fi
    echo -e "$INPUT Checked out branch '${BOLD}$branch_name${RESET}'."
}

clone-user() {
    local source_profile="$1"
    local new_profile="$2"

    [[ -z "$source_profile" ]] && { ls-users; read -rp "$INPUT Source profile to clone: " source_profile; }
    [[ -z "$new_profile" ]] && read -rp "$INPUT New profile name: " new_profile

    [[ -z "$source_profile" || -z "$new_profile" ]] && {
        echo -e "$ERROR Both source and new profile names are required."
        exit 1
    }

    local entry
    entry=$(grep "^${source_profile}|" "$ACCOUNTS_FILE")
    if [[ -z "$entry" ]]; then
        echo -e "$ERROR Profile '$source_profile' not found."
        exit 1
    fi

    if grep -q "^${new_profile}|" "$ACCOUNTS_FILE"; then
        echo -e "$ERROR Profile '$new_profile' already exists."
        exit 1
    fi

    IFS='|' read -r _ git_user git_email key_path <<< "$entry"
    echo "${new_profile}|${git_user}|${git_email}|${key_path}" >> "$ACCOUNTS_FILE"
    echo -e "$INPUT Cloned user profile '${BOLD}$source_profile${RESET}' -> '${BOLD}$new_profile${RESET}' ($git_user <$git_email>)."
}

gm-clone() {
    case "$1" in
        repo|repository)
            shift
            clone-repo "$@"
            ;;
        branch)
            shift
            clone-branch "$@"
            ;;
        user|account)
            shift
            clone-user "$@"
            ;;
        "")
            echo -e "$ERROR Missing target for 'gm clone'. Use: repo, branch, or user."
            exit 1
            ;;
        *)
            invalid "$1" "gm clone" repo branch user
            ;;
    esac
}

# --- LIBRARY, PROJECT, WIKI, ISSUES, PULLS & ANALYTICS ---

gm-library() {
    local sub="${1:-list}"
    shift 2>/dev/null || true

    case "$sub" in
        list|ls)
            echo -e "\n${BOLD}GM Libraries & Dependencies:${RESET}"
            if [[ -f "requirements.txt" ]]; then
                echo -e "  ${B_CYAN}Python (requirements.txt):${RESET}"
                grep -vE '^\s*(#|$)' requirements.txt | sed 's/^/    • /'
            fi
            if [[ -f "pyproject.toml" ]]; then
                echo -e "  ${B_CYAN}Python (pyproject.toml):${RESET}"
                grep -E '^\s*[a-zA-Z0-9_-]+\s*=' pyproject.toml | head -n 20 | sed 's/^/    • /'
            fi
            if [[ -f "package.json" ]]; then
                echo -e "  ${B_CYAN}Node (package.json):${RESET}"
                grep -E '"[^"]+":\s*"[^"]+"' package.json | sed 's/^/    • /'
            fi
            if [[ ! -f "requirements.txt" && ! -f "pyproject.toml" && ! -f "package.json" ]]; then
                echo -e "$INFO No dependency manifest found in current directory."
            fi
            echo ""
            ;;
        add|install)
            local pkg="$1"
            [[ -z "$pkg" ]] && read -rp "$INPUT Library/package to install: " pkg
            [[ -z "$pkg" ]] && { echo -e "$ERROR Package name cannot be empty."; exit 1; }
            if [[ -f "pyproject.toml" ]] && command -v uv >/dev/null 2>&1; then
                uv add "$pkg"
            elif command -v pip >/dev/null 2>&1; then
                pip install "$pkg" && pip freeze | grep -i "^${pkg%%[=<>]*}" >> requirements.txt
            else
                echo -e "$ERROR No supported package installer (uv/pip) found."
                exit 1
            fi
            ;;
        *)
            invalid "$sub" "gm library" list add install
            ;;
    esac
}

gm-project() {
    local sub="${1:-info}"
    shift 2>/dev/null || true

    case "$sub" in
        info|status)
            require_git_repo
            local top_dir name branch commits files
            top_dir=$(git rev-parse --show-toplevel)
            name=$(basename "$top_dir")
            branch=$(git symbolic-ref --short HEAD 2>/dev/null || echo "detached-HEAD")
            commits=$(git rev-list --count HEAD 2>/dev/null || echo 0)
            files=$(git ls-files 2>/dev/null | wc -l | tr -d ' ')
            echo -e "\n${BOLD}Project Overview: ${B_CYAN}${name}${RESET}"
            echo -e "  ${DIM}Path:${RESET}    $top_dir"
            echo -e "  ${DIM}Branch:${RESET}  $branch"
            echo -e "  ${DIM}Commits:${RESET} $commits"
            echo -e "  ${DIM}Tracked:${RESET} $files file(s)"
            echo ""
            ;;
        boards|list|ls)
            if ! command -v gh >/dev/null 2>&1; then
                echo -e "$WARN Install GitHub CLI ('gh') to view remote project boards."
                return
            fi
            gh project list --owner "@me" 2>/dev/null || echo -e "$WARN Could not fetch projects. Run 'gh auth login' first."
            ;;
        *)
            invalid "$sub" "gm project" info boards
            ;;
    esac
}

gm-wiki() {
    require_git_repo
    local remote_url wiki_url
    remote_url=$(git remote get-url origin 2>/dev/null)
    if [[ -z "$remote_url" ]]; then
        echo -e "$ERROR No remote 'origin' set. Run: ${B_CYAN}gm change source <url>${RESET}"
        exit 1
    fi

    wiki_url="${remote_url%.git}.wiki.git"
    local sub="${1:-status}"
    shift 2>/dev/null || true

    case "$sub" in
        clone)
            local dest="${1:-.wiki}"
            git clone "$wiki_url" "$dest" || {
                echo -e "$WARN Could not clone wiki ('$wiki_url'). Make sure Wiki is enabled on the remote repo."
                exit 1
            }
            echo -e "$INPUT Cloned wiki into '${BOLD}$dest${RESET}'."
            ;;
        open|url)
            local web_url="${remote_url%.git}/wiki"
            web_url="${web_url/git@github.com:/https://github.com/}"
            echo -e "$INFO Wiki URL: ${BOLD}$web_url${RESET}"
            ;;
        status|*)
            echo -e "$INFO Wiki remote target: ${BOLD}$wiki_url${RESET}"
            ;;
    esac
}

gm-issues() {
    require_git_repo
    if ! command -v gh >/dev/null 2>&1; then
        echo -e "$WARN GitHub CLI ('gh') is required for 'gm issues'. Install 'gh' and run 'gh auth login'."
        return
    fi

    local sub="${1:-list}"
    shift 2>/dev/null || true

    case "$sub" in
        list|ls)
            gh issue list "$@"
            ;;
        create|new)
            local title="$1"
            shift 2>/dev/null || true
            [[ -z "$title" ]] && read -rp "$INPUT Issue title: " title
            [[ -z "$title" ]] && { echo -e "$ERROR Issue title cannot be empty."; exit 1; }
            gh issue create --title "$title" "$@"
            ;;
        close)
            local num="$1"
            [[ -z "$num" ]] && read -rp "$INPUT Issue number to close: " num
            [[ -z "$num" ]] && { echo -e "$ERROR Issue number cannot be empty."; exit 1; }
            gh issue close "$num"
            ;;
        *)
            invalid "$sub" "gm issues" list create close
            ;;
    esac
}

gm-pulls() {
    require_git_repo
    if ! command -v gh >/dev/null 2>&1; then
        echo -e "$WARN GitHub CLI ('gh') is required for 'gm pulls'. Install 'gh' and run 'gh auth login'."
        return
    fi

    local sub="${1:-list}"
    shift 2>/dev/null || true

    case "$sub" in
        list|ls)
            gh pr list "$@"
            ;;
        create|new)
            local title="$1"
            shift 2>/dev/null || true
            [[ -z "$title" ]] && read -rp "$INPUT Pull request title: " title
            [[ -z "$title" ]] && { echo -e "$ERROR PR title cannot be empty."; exit 1; }
            gh pr create --title "$title" --fill "$@"
            ;;
        checkout|co)
            local num="$1"
            [[ -z "$num" ]] && read -rp "$INPUT PR number to checkout: " num
            [[ -z "$num" ]] && { echo -e "$ERROR PR number cannot be empty."; exit 1; }
            gh pr checkout "$num"
            ;;
        merge)
            local num="$1"
            [[ -z "$num" ]] && read -rp "$INPUT PR number to merge: " num
            [[ -z "$num" ]] && { echo -e "$ERROR PR number cannot be empty."; exit 1; }
            gh pr merge "$num"
            ;;
        *)
            invalid "$sub" "gm pulls" list create checkout merge
            ;;
    esac
}

gm-analytics() {
    require_git_repo
    local period="${1:-7 days ago}"

    echo -e "\n${BOLD}Push & Commit Analytics${RESET} ${DIM}(since: ${period})${RESET}:"
    local recent_commits
    recent_commits=$(git rev-list --count --since="$period" HEAD 2>/dev/null || echo 0)
    echo -e "  ${B_CYAN}Commits in window:${RESET} $recent_commits"

    echo -e "  ${B_CYAN}Commits by author:${RESET}"
    git shortlog -sn --since="$period" HEAD 2>/dev/null | sed 's/^/    /' || echo "    No commits in period"

    echo -e "  ${B_CYAN}Recent pushed branches / refs:${RESET}"
    git for-each-ref --sort=-committerdate refs/remotes/ \
        --format='    %(refname:short) -> %(committerdate:relative) (%(contents:subject))' 2>/dev/null | head -n 8

    echo -e "  ${B_CYAN}Code churn (files touched):${RESET}"
    git log --since="$period" --stat --oneline 2>/dev/null | grep -E '^\s*[^|]+\s*\|' | wc -l | awk '{print "    " $1 " file touch(es)"}'
    echo ""
}

# --- MAIN COMMAND ROUTER ---

case "$1" in
    create)
        shift
        create "$@"
        ;;
    remove|rm)
        shift
        remove-router "$@"
        ;;
    ls)
        shift
        ls-router "$@"
        ;;
    change)
        shift
        change-router "$@"
        ;;
    switch)
        switch-account "$2"
        ;;
    current)
        current-account
        ;;
    sync)
        gm-sync
        ;;
    save)
        shift
        gm-save "$@"
        ;;
    push)
        shift
        gm-push "$@"
        ;;
    pull)
        shift
        gm-pull "$@"
        ;;
    clone)
        shift
        gm-clone "$@"
        ;;
    undo)
        gm-undo
        ;;
    log)
        shift
        gm-log "$@"
        ;;
    library|lib)
        shift
        gm-library "$@"
        ;;
    project|proj)
        shift
        gm-project "$@"
        ;;
    wiki)
        shift
        gm-wiki "$@"
        ;;
    issues|issue)
        shift
        gm-issues "$@"
        ;;
    pulls|pull-request|pr)
        shift
        gm-pulls "$@"
        ;;
    analytics|stats)
        shift
        gm-analytics "$@"
        ;;
    help|"")
        help
        ;;
    *)
        invalid "$1" "gm" create remove rm ls change clone switch current sync save push pull undo log library project wiki issues pulls analytics help
        ;;
esac
