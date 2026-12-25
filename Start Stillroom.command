#!/bin/zsh
set -eu
cd "${0:A:h}"
if [[ ! -x .venv/bin/python ]]; then
  print 'Local Python environment missing. See README.md for installation.'
  read '?Press Return to close.'
  exit 1
fi
if curl --noproxy '*' -fsS --max-time 1 http://127.0.0.1:8765/api/health >/dev/null 2>&1; then
  open http://127.0.0.1:8765
  exit 0
fi
(sleep 2; open http://127.0.0.1:8765) &
exec .venv/bin/python server.py
