#!/bin/sh
# ./build.sh                                        — универсальный архив
# ./build.sh --hosts api.anthropic.com api.openai.com generativelanguage.googleapis.com openrouter.ai
#                                                     — разрешить только перечисленные адреса (плюс домашнюю сеть)
set -e
cd "$(dirname "$0")"
if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' >/dev/null 2>&1; then
  PY=python3
elif python -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' >/dev/null 2>&1; then
  PY=python
else
  echo "Нужен Python 3.10 или новее" >&2
  exit 1
fi
exec "$PY" build.py "$@"
