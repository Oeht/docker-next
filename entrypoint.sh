#!/bin/bash
set -euo pipefail

APP_DIR="/app"
HOST_SRC="/host-src"
HOST_PUBLIC="/host-public"

cd "$APP_DIR"

# 1) Bootstrap Next.js app only if missing (scaffold in a temporary directory to avoid conflicts)
if [ ! -f package.json ]; then
  echo "[init] Scaffolding Next.js in a temp directory..."
  TMP_PARENT="$(mktemp -d)"
  SAFE="$TMP_PARENT/app"
  mkdir -p "$SAFE"

  # Run create-next-app non-interactively; fall back to piping 'No' if a prompt still slips through
  if ! CI=1 npx create-next-app@latest "$SAFE"       --use-npm --eslint --tailwind --src-dir --app --ts --no-git 2>/dev/null; then
    printf "No\n" | npx create-next-app@latest "$SAFE"       --use-npm --eslint --tailwind --src-dir --app --ts --no-git
  fi

  # Copy everything into the app volume EXCEPT node_modules and folders we manage via host mounts
  rsync -a     --exclude node_modules     --exclude src     --exclude public     "$SAFE"/ "$APP_DIR"/ || rc=$?; if [ "${rc:-0}" -ne 0 ] && [ "${rc:-0}" -ne 24 ]; then exit "$rc"; fi

  # Seed host src/public if empty (so your local ./src and ./public receive files)
  mkdir -p "$HOST_SRC" "$HOST_PUBLIC" || true
  if [ -d "$SAFE/src" ]; then
    if [ -z "$(ls -A "$HOST_SRC" 2>/dev/null || true)" ]; then
      echo "[seed] Seeding host ./src from scaffold"
      rsync -a "$SAFE/src/" "$HOST_SRC/"
    else
      echo "[seed] Keeping existing host ./src"
    fi
  fi
  if [ -d "$SAFE/public" ]; then
    if [ -z "$(ls -A "$HOST_PUBLIC" 2>/dev/null || true)" ]; then
      echo "[seed] Seeding host ./public from scaffold"
      rsync -a "$SAFE/public/" "$HOST_PUBLIC/"
    else
      echo "[seed] Keeping existing host ./public"
    fi
  fi

  rm -rf "$TMP_PARENT"
fi

# 1b) Normalize any stray root files into src/app + public inside the app volume (safety)
if [ -d "$APP_DIR/app" ] && [ ! -d "$APP_DIR/src/app" ]; then
  echo "[normalize] Moving ./app -> ./src/app"
  mkdir -p "$APP_DIR/src"
  rsync -a "$APP_DIR/app/" "$APP_DIR/src/app/"
  rm -rf "$APP_DIR/app"
fi
if [ -f "$APP_DIR/page.tsx" ]; then
  echo "[normalize] Moving ./page.tsx -> ./src/app/page.tsx"
  mkdir -p "$APP_DIR/src/app"
  mv "$APP_DIR/page.tsx" "$APP_DIR/src/app/page.tsx"
fi
if [ -f "$APP_DIR/layout.tsx" ]; then
  echo "[normalize] Moving ./layout.tsx -> ./src/app/layout.tsx"
  mkdir -p "$APP_DIR/src/app"
  mv "$APP_DIR/layout.tsx" "$APP_DIR/src/app/layout.tsx"
fi
if [ -f "$APP_DIR/globals.css" ]; then
  echo "[normalize] Moving ./globals.css -> ./src/app/globals.css"
  mkdir -p "$APP_DIR/src/app"
  mv "$APP_DIR/globals.css" "$APP_DIR/src/app/globals.css"
fi
if [ -f "$APP_DIR/favicon.ico" ]; then
  echo "[normalize] Moving ./favicon.ico -> ./public/favicon.ico"
  mkdir -p "$APP_DIR/public"
  mv "$APP_DIR/favicon.ico" "$APP_DIR/public/favicon.ico"
fi

# 2) Guard: package.json must exist now
if [ ! -f package.json ]; then
  echo "[error] package.json is still missing after scaffold. Check logs above." >&2
  exit 1
fi

# 3) One-time initial sync: host -> app (so Next dev reads the same src/public)
mkdir -p "$APP_DIR/src" "$APP_DIR/public"
rsync -a --delete "$HOST_SRC"/ "$APP_DIR/src/" || true
rsync -a --delete "$HOST_PUBLIC"/ "$APP_DIR/public/" || true

# 4) Polling sync: host -> app (simple and reliable in Docker/WSL)
poll_sync() {
  while true; do
    rsync -a --delete "$HOST_SRC"/ "$APP_DIR/src/" >/dev/null 2>&1 || true
    rsync -a --delete "$HOST_PUBLIC"/ "$APP_DIR/public/" >/dev/null 2>&1 || true
    sleep 0.5
  done
}
poll_sync &

# 5) Install dependencies if missing
if [ ! -x node_modules/.bin/next ]; then
  echo "[deps] Installing dependencies..."
  npm ci || npm install
fi

# 6) Start Next.js dev server
echo "[start] next dev on 0.0.0.0:3000"
exec npm run dev -- --hostname 0.0.0.0 --port 3000
