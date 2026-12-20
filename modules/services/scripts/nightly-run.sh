repo_dir="$state_dir/repo"
gcroots_dir="/nix/var/nix/gcroots/nix-nightly"
mkdir -p "$gcroots_dir"
stage="clean stale gcroot staging"
cleanup_stale_gcroot_staging

branch="main"
repo_url="git@github.com:Irgendeinwer/NixOS-Dotfiles.git"

stage="sync $branch from $repo_url"
if [ ! -d "$repo_dir/.git" ]; then
  rm -rf "$repo_dir"
  repo_git clone --branch "$branch" "$repo_url" "$repo_dir"
fi

cd "$repo_dir"
repo_git rebase --abort 2>/dev/null || true
repo_git merge --abort 2>/dev/null || true
repo_git remote set-url origin "$repo_url"
repo_git fetch origin "$branch"
repo_git checkout -f -B "$branch" "origin/$branch"
repo_git reset --hard "origin/$branch"
repo_git clean -fdx

stage="flake update"
lock_updated=0
flake_nix flake update nixpkgs
if repo_git diff --quiet flake.lock; then
  echo "No nixpkgs updates available; pre-building current $branch closures."
  add_summary "nixpkgs: up to date; lockfile update skipped"
else
  echo "New nixpkgs revision found; updating remaining flake inputs."
  flake_nix flake update
  lock_updated=1
  add_summary "flake.lock: updated"
fi

add_summary "hosts: ${hosts[*]}"
tmp_gcroots="$(mktemp -d "$gcroots_dir/.staging.XXXXXX")"

# Evaluate and build hosts sequentially so only one NixOS evaluation heap
# stays resident in RAM at a time, while staging each result inside
# /nix/var/nix/gcroots immediately so min-free auto-GC cannot sweep
# earlier closures during subsequent builds.
for host in "${hosts[@]}"; do
  stage="pre-build $host"
  # Background + wait so the shell can handle SIGTERM during a stalled
  # client request and run the bounded notification/cleanup path.
  flake_nix build --out-link "$tmp_gcroots/host-$host" \
    ".#nixosConfigurations.$host.config.system.build.toplevel" &
  build_pid="$!"
  if wait "$build_pid"; then
    build_pid=""
  else
    build_status="$?"
    build_pid=""
    exit "$build_status"
  fi
done

stage="commit and push flake.lock"
if [ "$lock_updated" -eq 1 ] && ! repo_git diff --quiet flake.lock; then
  repo_git config user.name "Irgendeinwer"
  repo_git config user.email "175053643+Irgendeinwer@users.noreply.github.com"
  repo_git add flake.lock
  repo_git commit -m "chore(flake): update inputs"
  if repo_git push origin "HEAD:$branch"; then
    add_summary "push: pushed flake.lock to $branch"
  else
    echo "nix-nightly-update: could not push flake.lock; deferring activation and releasing staged roots on exit." >&2
    add_summary "push: failed; activation deferred until the next run"
    activation_deferred=1
  fi
else
  add_summary "push: not needed"
fi

complete_nightly_run
stage="done"
