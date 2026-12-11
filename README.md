# GM (gitm) — Git Manager

A lightweight, modular Bash CLI wrapper for managing multiple Git identities, isolated SSH keys, branches, and repositories from a single intuitive interface.

**Features**
	• Multi-Account & SSH Isolation: Create separate profiles (e.g., personal, work) with dedicated Ed25519 SSH keys and automatic core.sshCommand binding (IdentitiesOnly=yes).  
	• Streamlined Git Workflows: Save, push (auto-upstream), rebase-pull, soft-undo, and view clean commit graphs with short commands.  
	• Repository & Branch Tracking: Track local and remote repositories, inspect public/private visibility, view tree-structured repo summaries, and clean up stale branches.  	
	• Smart Typo Suggestions: Built-in Levenshtein edit-distance matching suggests the closest valid command when you make a typo.  
	• GitHub CLI (`gh`) Integration: Optionally create, rename, change visibility (public/private), and delete repositories directly on GitHub.  

**Project Structure**
Configuration and tracking registries are stored automatically in ~/.config/gm/:  
• `~/.config/gm/accounts.conf` — Saved user profiles and SSH key paths
• `~/.config/gm/repos.conf` — Tracked local repositories and remotes

Prerequisites

• Bash (4.0+)
• Git
• OpenSSH (`ssh-keygen`)
• GitHub CLI (`gh`) (optional — enables direct GitHub repository creation, visibility toggling, renaming, and deletion)

Installation

1. Clone the repository:bash
```
git clone git@github.com:Hazim-Arch/gm.git
cd gm
```

3. Make the main script executable:bash
`chmod +x gitm`

5. Symlink to your PATH so you can run gitm from anywhere:bash
```
mkdir -p ~/.local/bin
ln -sf "$(pwd)/gitm" ~/.local/bin/gitm
```
(Ensure `~/.local/bin` is included in your shell's $PATH.)

Quick Start


1. Set Up Your Profile

Create a new profile with an isolated SSH key, or import your existing Git configuration:
bash
# Create a new profile and generate an SSH key
gitm create account personal "Your Name" "you@example.com"

# Or import existing Git config / commit authors
gitm sync
Use code with caution.

2. Initialize & Push a Project

bash
gitm create repo my-project
cd my-project
gitm save "Initial commit"
gitm push

Command Reference


Account Management


Command	Description
gitm create account [profile] [name] [email]
	Create a profile, generate an Ed25519 SSH key, and activate it
gitm remove account <profile>
	Delete a profile and its GM-generated SSH key
gitm switch <profile>
	Switch active Git user, email, and SSH key
gitm current
	Display active Git name, email, and core.sshCommand
gitm change user <new-name>
	Update the active profile's Git display name
gitm sync
	Scan Git config and repo history to import users into GM


Repository & Branch Management


Command	Description
gitm create repo <name> [remote-url|public|private]
	Initialize a new repo, optionally create on GitHub, and register it
gitm create branch <name>
	Create and switch to a new local branch
gitm remove repo <name-or-path>
	Untrack a repo and optionally delete it from disk/GitHub
gitm remove branch <name|--all>
	Delete a specific branch or all non-active local branches
gitm change repo <url|name|public|private>
	Update remote URL, rename repo/folder, or toggle GitHub visibility
gitm change branch <new-name>
	Rename the current branch


Inspection & Listing


Command	Description
gitm ls users
	List all saved GM profiles and highlight the active user
gitm ls repos
	List all tracked repositories with visibility and latest commit
gitm ls branches
	List local branches with upstream visibility and latest commit
gitm ls status
	Show active user alongside compact git status -sb
gitm ls full
	Display a tree view of the current branch, remote, and top-level files
gitm ls ignored
	List all git-ignored files and directories


Everyday Git Workflows


Command	Description
gitm save [message]
	Stage all changes (git add -A) and commit with the active profile
gitm push
	Push current branch (automatically sets -u origin <branch> on first push)
gitm pull
	Pull latest remote changes using rebase (git pull --rebase)
gitm change msg [file] <message>
	Amend the latest commit message or commit a specific file
gitm undo
	Soft-reset the last commit (HEAD~1) while keeping changes staged
gitm log [count]
	Display a colorized commit graph (defaults to last 15 commits)
gitm help
	Show the built-in CLI help menu


License

MIT
