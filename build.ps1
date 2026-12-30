# Сборка AI API Bridge на Windows.
# .\build.ps1                                      — универсальная сборка
# .\build.ps1 --hosts api.anthropic.com api.openai.com generativelanguage.googleapis.com openrouter.ai
#              — только перечисленные адреса (плюс домашняя сеть)
$ErrorActionPreference = "Stop"
$python = Get-Command python -ErrorAction SilentlyContinue
if (-not $python) { $python = Get-Command py -ErrorAction SilentlyContinue }
if (-not $python) { throw "Нужен Python 3.10 или новее" }
& $python.Source (Join-Path $PSScriptRoot "build.py") @args
exit $LASTEXITCODE
