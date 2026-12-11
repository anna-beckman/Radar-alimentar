@echo off
setlocal
cd /d "%~dp0"

echo ========================================================
echo   Gerando RadarAlimentarPC.exe (Windows Nativo)
echo ========================================================

python -m pip install --upgrade pip
python -m pip install -r requirements-desktop.txt

python -m PyInstaller ^
  --noconfirm ^
  --clean ^
  --onefile ^
  --noconsole ^
  --name "RadarAlimentarPC" ^
  --add-data "web;web" ^
  app.py

echo.
echo Concluido! Executavel gerado em: dist\RadarAlimentarPC.exe
echo Na primeira execucao no Windows, aceite a janela do Firewall para permitir acesso via Hotspot na rede local.
pause
