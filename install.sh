#!/usr/bin/env bash
# install.sh - Checkpoint installer with dependency management
#
# One-liner installation:
#   curl -fsSL https://raw.githubusercontent.com/Open-Technology-Foundation/checkpoint/main/install.sh | bash
#   INSTALL_DIR=~/.local/bin bash install.sh  # Custom location
#
# Environment variables:
#   INSTALL_DIR    - Installation directory (default: /usr/local/bin)
#   MAN_DIR        - Man page directory (default: /usr/local/share/man/man1)
#   COMPLETION_DIR - Bash completion directory (default: /usr/share/bash-completion/completions)
#   REPO_URL       - Repository URL for downloads
#   BRANCH         - Git branch to download from (default: main)

# Require Bash >= 4.4 for inherit_errexit before enabling any version-gated shopt.
(( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4) )) \
  || { >&2 echo "${0##*/}: requires Bash >= 4.4 (have ${BASH_VERSION:-unknown})"; exit 2; }

set -euo pipefail
shopt -s inherit_errexit shift_verbose extglob nullglob

# =============================================================================
# CONFIGURATION
# =============================================================================

INSTALL_DIR="${INSTALL_DIR:-/usr/local/bin}"
MAN_DIR="${MAN_DIR:-/usr/local/share/man/man1}"
COMPLETION_DIR="${COMPLETION_DIR:-/usr/share/bash-completion/completions}"
REPO_URL="${REPO_URL:-https://github.com/Open-Technology-Foundation/checkpoint}"
BRANCH="${BRANCH:-main}"

# Terminal colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# Messaging functions
info() { echo -e "${GREEN}[INFO]${NC} $*" >&2; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*" >&2; }
error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }
die() { error "$*"; exit 1; }

# Download scratch directory; removed on any exit (success, failure, signal).
temp_dir=''
cleanup() {
  local -i rc=${1:-$?}
  trap - SIGINT SIGTERM EXIT          # disarm to avoid re-entry
  if [[ -n ${temp_dir:-} ]]; then
    rm -rf "$temp_dir"
  fi
  exit "$rc"
}
trap 'cleanup $?' SIGINT SIGTERM EXIT

# need_arg: die unless an arg-taking option actually has its argument
# Args: "$@" from the option site (option name is $1, its value would be $2)
need_arg() { (($# >= 2)) || die "Option ${1} requires an argument"; }

# =============================================================================
# HELPER FUNCTIONS
# =============================================================================

# detect_os: Identify the operating system for package manager selection
detect_os() {
  if [[ "$OSTYPE" == "linux-gnu"* ]]; then
    if [[ -f /etc/debian_version ]]; then
      echo "debian"
    elif [[ -f /etc/redhat-release ]]; then
      echo "redhat"
    elif [[ -f /etc/arch-release ]]; then
      echo "arch"
    elif [[ -f /etc/alpine-release ]]; then
      echo "alpine"
    else
      echo "linux"
    fi
  elif [[ "$OSTYPE" == "darwin"* ]]; then
    echo "macos"
  else
    echo "unknown"
  fi
}

# Check if running as root
check_root() {
  (( EUID == 0 ))
}

# Install dependencies based on OS
install_dependencies() {
  local os
  os=$(detect_os)
  info "Detected OS: $os"

  # Check for required commands
  local missing_deps=()
  local cmd

  # Core dependencies
  for cmd in rsync find stat; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing_deps+=("$cmd")
    fi
  done

  # Optional but recommended
  local optional_deps=()
  if ! command -v hardlink >/dev/null 2>&1; then
    optional_deps+=("hardlink")
  fi

  if (( ${#missing_deps[@]} == 0 )); then
    info "All required dependencies are already installed"
  else
    warn "Missing required dependencies: ${missing_deps[*]}"

    case "$os" in
      debian)
        info "Installing dependencies using apt-get..."
        if check_root; then
          apt-get update -qq || die "apt-get update failed"
          apt-get install -y rsync findutils coreutils || die "apt-get install failed"
        else
          die "Please run with sudo to install dependencies"
        fi
        ;;
      redhat)
        info "Installing dependencies using yum/dnf..."
        if check_root; then
          if command -v dnf >/dev/null 2>&1; then
            dnf install -y rsync findutils coreutils || die "dnf install failed"
          else
            yum install -y rsync findutils coreutils || die "yum install failed"
          fi
        else
          die "Please run with sudo to install dependencies"
        fi
        ;;
      arch)
        info "Installing dependencies using pacman..."
        if check_root; then
          pacman -Sy --noconfirm rsync findutils coreutils || die "pacman install failed"
        else
          die "Please run with sudo to install dependencies"
        fi
        ;;
      alpine)
        info "Installing dependencies using apk..."
        if check_root; then
          apk add --no-cache rsync findutils coreutils || die "apk add failed"
        else
          die "Please run with sudo to install dependencies"
        fi
        ;;
      macos)
        if command -v brew >/dev/null 2>&1; then
          info "Installing dependencies using Homebrew..."
          brew install rsync findutils coreutils || die "brew install failed"
        else
          warn "Homebrew not found. Please install dependencies manually:"
          warn "  brew install rsync findutils coreutils hardlink"
        fi
        ;;
      *)
        warn "Unknown OS. Please install these dependencies manually:"
        warn "  Required: rsync find stat"
        warn "  Optional: hardlink"
        ;;
    esac
  fi

  # Optional dependencies are not auto-installed (hardlink is the only one and
  # checkpoint degrades gracefully without it); just advise the user.
  if (( ${#optional_deps[@]} > 0 )); then
    warn "Optional dependencies not found: ${optional_deps[*]}"
    warn "Checkpoint will work without them but with reduced functionality"
  fi
}

# Download checkpoint script and manpage
download_checkpoint() {
  local temp_dir
  temp_dir=$(mktemp -d)
  cd "$temp_dir" || die "Failed to create temporary directory"

  info "Downloading checkpoint..."

  # Try curl first, then wget
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "${REPO_URL}/raw/${BRANCH}/checkpoint" -o checkpoint || \
      die "Failed to download checkpoint"
    curl -fsSL "${REPO_URL}/raw/${BRANCH}/checkpoint.1" -o checkpoint.1 || \
      warn "Could not download manpage (will skip manpage installation)"
    curl -fsSL "${REPO_URL}/raw/${BRANCH}/checkpoint.bash_completion" -o checkpoint.bash_completion || \
      warn "Could not download bash completion (will skip completion installation)"
  elif command -v wget >/dev/null 2>&1; then
    wget -q "${REPO_URL}/raw/${BRANCH}/checkpoint" -O checkpoint || \
      die "Failed to download checkpoint"
    wget -q "${REPO_URL}/raw/${BRANCH}/checkpoint.1" -O checkpoint.1 || \
      warn "Could not download manpage (will skip manpage installation)"
    wget -q "${REPO_URL}/raw/${BRANCH}/checkpoint.bash_completion" -O checkpoint.bash_completion || \
      warn "Could not download bash completion (will skip completion installation)"
  else
    die "Neither curl nor wget found. Please install one of them."
  fi

  # Verify download
  if [[ ! -f checkpoint ]] || [[ ! -s checkpoint ]]; then
    die "Downloaded file is empty or missing"
  fi

  # Make executable
  chmod +x checkpoint

  # Only output the directory path to stdout
  echo "$temp_dir"
}

# Install man page from downloaded checkpoint.1
install_manpage() {
  local checkpoint_path="$1"
  local temp_dir
  temp_dir=$(dirname "$checkpoint_path")
  local manpage="$temp_dir/checkpoint.1"

  # Check if manpage was downloaded
  if [[ ! -f "$manpage" ]]; then
    warn "Man page not available, skipping installation"
    return 0
  fi

  # Install man page
  if check_root || [[ -w "$MAN_DIR" ]]; then
    info "Installing man page to $MAN_DIR..."
    mkdir -p "$MAN_DIR" || die "Failed to create man directory ${MAN_DIR}"
    cp "$manpage" "$MAN_DIR/checkpoint.1" || die "Failed to install man page to ${MAN_DIR}"

    # Update man database if available
    if command -v mandb >/dev/null 2>&1; then
      mandb -q ||:
    elif command -v makewhatis >/dev/null 2>&1; then
      makewhatis "$MAN_DIR" ||:
    fi
  else
    warn "Cannot install man page to $MAN_DIR (no write permission)"
    warn "To install manually: sudo cp $manpage $MAN_DIR/"
  fi
}

# Install checkpoint script
install_checkpoint() {
  local checkpoint_path="$1"
  
  # Check if we can write to install directory
  if check_root || [[ -w "$INSTALL_DIR" ]]; then
    # Remove any existing checkpoint files/symlinks
    if [[ -e "$INSTALL_DIR/checkpoint" || -L "$INSTALL_DIR/checkpoint" ]]; then
      info "Removing existing checkpoint at $INSTALL_DIR/checkpoint..."
      rm -f "$INSTALL_DIR/checkpoint"
    fi

    if [[ -e "$INSTALL_DIR/chkpoint" || -L "$INSTALL_DIR/chkpoint" ]]; then
      info "Removing existing chkpoint symlink at $INSTALL_DIR/chkpoint..."
      rm -f "$INSTALL_DIR/chkpoint"
    fi

    info "Installing checkpoint to $INSTALL_DIR..."
    cp "$checkpoint_path" "$INSTALL_DIR/checkpoint" || die "Failed to copy checkpoint to ${INSTALL_DIR}"
    chmod +x "$INSTALL_DIR/checkpoint" || die "Failed to set execute bit on ${INSTALL_DIR}/checkpoint"
    
    # Create symlink for shorter command
    ln -sf "$INSTALL_DIR/checkpoint" "$INSTALL_DIR/chkpoint" ||:
  else
    die "Cannot install to $INSTALL_DIR. Please run with sudo or set INSTALL_DIR to a writable location"
  fi
}

# Install bash completion from downloaded file
install_completion() {
  local checkpoint_path="$1"
  local temp_dir
  temp_dir=$(dirname "$checkpoint_path")
  local completion="$temp_dir/checkpoint.bash_completion"

  # Check if completion was downloaded
  if [[ ! -f "$completion" ]]; then
    warn "Bash completion not available, skipping installation"
    return 0
  fi

  # Install completion file
  if check_root || [[ -w "$COMPLETION_DIR" ]]; then
    info "Installing bash completion to $COMPLETION_DIR..."
    mkdir -p "$COMPLETION_DIR" || die "Failed to create completion directory ${COMPLETION_DIR}"
    cp "$completion" "$COMPLETION_DIR/checkpoint" || die "Failed to install bash completion to ${COMPLETION_DIR}"

    # Create symlink for chkpoint alias
    ln -sf "$COMPLETION_DIR/checkpoint" "$COMPLETION_DIR/chkpoint" 2>/dev/null ||:
  else
    warn "Cannot install bash completion to $COMPLETION_DIR (no write permission)"
    warn "To install manually: sudo cp $completion $COMPLETION_DIR/checkpoint"
  fi
}

# Verify installation
verify_installation() {
  info "Verifying installation..."
  
  # Check if checkpoint is in PATH
  if command -v checkpoint >/dev/null 2>&1; then
    local installed_version
    # Tolerate a version-format change: a non-matching grep must not abort the
    # verification step under pipefail.
    installed_version=$(checkpoint --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1) \
      || installed_version='unknown'
    info "Checkpoint $installed_version successfully installed!"
    info "Location: $(command -v checkpoint)"
    
    # Check man page
    if man -w checkpoint >/dev/null 2>&1; then
      info "Man page installed. Use 'man checkpoint' for documentation"
    fi
    
    return 0
  else
    error "Installation verification failed"
    error "You may need to add $INSTALL_DIR to your PATH"
    return 1
  fi
}

# Main installation flow
main() {
  # Banner is status, not data => stderr.
  {
    echo "==================================="
    echo "Checkpoint Installation Script"
    echo "==================================="
    echo
  } >&2

  # Check for help
  if [[ ${1:-} == '--help' || ${1:-} == '-h' ]]; then
    cat << EOF
Usage: $0 [OPTIONS]

OPTIONS:
  -h, --help            Show this help message
  --install-dir DIR     Set installation directory (default: $INSTALL_DIR)
  --man-dir DIR         Set man page directory (default: $MAN_DIR)
  --completion-dir DIR  Set bash-completion directory (default: $COMPLETION_DIR)
  --skip-deps           Skip dependency installation
  --branch BRANCH       Install from specific git branch (default: $BRANCH)

Note: the --install-dir/--man-dir/--completion-dir flags take an argument and
so require a non-piped invocation (run \`ENV=val ... | bash\` to set those over
a piped install, or download the script and run it directly with the flags).

ENVIRONMENT VARIABLES:
  INSTALL_DIR          Installation directory for checkpoint script
  MAN_DIR              Installation directory for man page
  COMPLETION_DIR       Installation directory for bash completion
  REPO_URL             Git repository URL
  BRANCH               Git branch to install from

EXAMPLES:
  # Standard installation
  curl -fsSL https://example.com/install.sh | bash

  # Install to custom location
  curl -fsSL https://example.com/install.sh | INSTALL_DIR=~/.local/bin bash

  # Install without sudo (to user directory)
  curl -fsSL https://example.com/install.sh | INSTALL_DIR=~/.local/bin MAN_DIR=~/.local/share/man/man1 bash
EOF
    exit 0
  fi

  # Parse arguments. Canonical form: arms shift only an option's *value*; the
  # trailing shift consumes the option token itself.
  while (($#)); do case $1 in
    --install-dir)    need_arg "$@"; INSTALL_DIR=$2; shift ;;
    --man-dir)        need_arg "$@"; MAN_DIR=$2; shift ;;
    --completion-dir) need_arg "$@"; COMPLETION_DIR=$2; shift ;;
    --branch)         need_arg "$@"; BRANCH=$2; shift ;;
    --skip-deps)      SKIP_DEPS=1 ;;
    --)               shift; break ;;
    -*)               die "Unknown option: $1" ;;
    *)                die "Unexpected argument: $1" ;;
  esac; shift; done

  # Install dependencies
  if (( ${SKIP_DEPS:-0} == 0 )); then
    install_dependencies
  else
    info "Skipping dependency installation"
  fi

  # Download checkpoint. temp_dir is the script-scope cleanup target (the EXIT
  # trap removes it). The assignment must not be masked by 'local' (SC2155),
  # so a download failure actually aborts the install.
  temp_dir=$(download_checkpoint) || die "Failed to download checkpoint"
  [[ -n $temp_dir && -d $temp_dir ]] || die "Download did not produce a temp directory"
  local checkpoint_path="$temp_dir/checkpoint"
  
  # Install checkpoint
  install_checkpoint "$checkpoint_path"
  
  # Install man page
  install_manpage "$checkpoint_path"

  # Install bash completion
  install_completion "$checkpoint_path"

  # Cleanup
  rm -rf "$temp_dir"
  
  # Verify
  if verify_installation; then
    echo
    info "Installation complete!"
    info "Run 'checkpoint --help' to get started"
  else
    die "Installation failed"
  fi
}

# Run main function
main "$@"

#fin