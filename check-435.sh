#!/usr/bin/env bash
# Temporary check for our own fork. Never include it in the pull request.
# Repeats the report in issue 435 with a real Python and the real pyright,
# without and with the hook, and times both.
set -euo pipefail

export PYENV_ROOT="$HOME/pyenv-435"
git clone -q --depth 1 https://github.com/pyenv/pyenv "$PYENV_ROOT"
plugin="$PYENV_ROOT/plugins/pyenv-virtualenv"
mkdir -p "$plugin"
cp -R bin etc libexec shims "$plugin/"
export PATH="$PYENV_ROOT/shims:$PYENV_ROOT/bin:$PATH"
echo "Pyenv $(git -C "$PYENV_ROOT" rev-parse --short HEAD), $(env bash --version | sed -n 1p)"

echo "===== set up"
pyenv install 3.13
base="$(pyenv latest 3.13)"
base_bin="$PYENV_ROOT/versions/$base/bin"
PYENV_VERSION="$base" pyenv virtualenv --system-site-packages "$base" shared
PYENV_VERSION="$base" python -m pip install -q --disable-pip-version-check pyright virtualenv
PYENV_VERSION="$base" python -m virtualenv -q --system-site-packages "$PYENV_ROOT/versions/shared-virtualenv"
for env in shared shared-virtualenv; do
  PYENV_VERSION="$env" python -m pip install -q --disable-pip-version-check kopf
  echo "--- $env/pyvenv.cfg"
  cat "$PYENV_ROOT/versions/$env/pyvenv.cfg"
done

# a shell script and a Python script that exist only in the source version
printf '#!/bin/sh\necho "  python3 in PATH: $(python3 -c "import sys; print(sys.prefix)")"\n' > "$base_bin/probe-sh"
printf '#!%s\nimport shutil, sys\nprint("  runs on:         " + sys.prefix)\nprint("  python3 in PATH: " + shutil.which("python3"))\n' "$base_bin/python" > "$base_bin/probe-py"
printf '#!/bin/sh\nexit 0\n' > "$PYENV_ROOT/versions/shared/bin/noop"
chmod +x "$base_bin/probe-sh" "$base_bin/probe-py" "$PYENV_ROOT/versions/shared/bin/noop"

# Pyenv does not find inherited commands until pyenv-virtualenv #564 is merged. This stands in for it.
mkdir -p "$PYENV_ROOT/pyenv.d/which"
cat > "$PYENV_ROOT/pyenv.d/which/stand-in.bash" <<HOOK
if [ -z "\$PYENV_COMMAND_PATH" ] && [[ "\$(pyenv-version-name)" == shared* ]] && [ -f "$base_bin/\$PYENV_COMMAND" ]; then
  PYENV_COMMAND_PATH="$base_bin/\$PYENV_COMMAND"
fi
HOOK
pyenv rehash

hook="etc/pyenv.d/exec/system-site-packages.bash"
use() { # with | without
  if [ "$1" = with ]; then cp "$hook" "$plugin/$hook"; else rm -f "$plugin/$hook"; fi
}

echo 'import kopf' > sample.py
unexpected=0
for state in without with; do
  use "$state"
  for env in shared shared-virtualenv "$base"; do
    echo "===== $state the hook, version: $env"
    PYENV_VERSION="$env" probe-sh
    PYENV_VERSION="$env" probe-py
    if PYENV_VERSION="$env" pyright sample.py; then resolved=yes; else resolved=no; fi
    expected=no
    if [ "$state" = with ] && [ "$env" != "$base" ]; then expected=yes; fi
    echo "  pyright finds kopf: $resolved (expected: $expected)"
    if [ "$resolved" != "$expected" ]; then unexpected=$((unexpected + 1)); fi
  done
done

echo "===== hand-edited pyvenv.cfg, with the hook"
cfg="$PYENV_ROOT/versions/shared/pyvenv.cfg"
cp "$cfg" saved.cfg
check() { # description, expected, actual
  if [ "$2" = "$3" ]; then echo "  as expected: $1: $3"; else echo "  UNEXPECTED: $1: $3 instead of $2"; unexpected=$((unexpected + 1)); fi
}
python_inherits() { if PYENV_VERSION=shared python -c 'import pyright' 2> /dev/null; then echo yes; else echo no; fi; }
python3_in_path() { PYENV_VERSION=shared probe-sh | sed 's/^ *python3 in PATH: //'; }

sed 's/ *= */=/' saved.cfg > "$cfg"
grep -E '^(home|include)' "$cfg"
check "Python itself sees the source version's packages" yes "$(python_inherits)"
check "python3 for an inherited command" "$PYENV_ROOT/versions/shared" "$(python3_in_path)"

sed 's/^\(include-system-site-packages = true\)$/\1-ish/' saved.cfg > "$cfg"
grep -E '^(home|include)' "$cfg"
check "Python itself sees the source version's packages" no "$(python_inherits)"
check "python3 for an inherited command" "$PYENV_ROOT/versions/$base" "$(python3_in_path)"
cp saved.cfg "$cfg"

echo "===== time per command, for a command of the virtualenv itself"
per_run() {
  perl -MTime::HiRes=time -e 'my $t = time; for (1..20) { system(@ARGV) == 0 or die "failed\n" } printf "%.2f", (time - $t) * 1000 / 20' "$@"
}
export PYENV_VERSION=shared
for round in 1 2 3 4 5 6 7 8 9 10; do
  use without; without="$(per_run pyenv exec noop)"
  use with; with="$(per_run pyenv exec noop)"
  echo "TIME without $without ms, with $with ms"
done

echo "===== unexpected results: $unexpected"
[ "$unexpected" -eq 0 ]
