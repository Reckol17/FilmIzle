@echo off
title FilmIzle Baslatici
cd /d "%~dp0"
set PYTHONUTF8=1

echo ==============================================
echo   FilmIzle Windows + mpv Baslatiliyor
echo ==============================================
echo.

REM 1. Python 3 kontrolu (Microsoft Store sahte python.exe stub'ini atlar)
set "PYCMD="
python -c "import sys; raise SystemExit(0 if sys.version_info[0] == 3 else 1)" >nul 2>nul
if not errorlevel 1 goto :use_python
py -3 -c "import sys; raise SystemExit(0 if sys.version_info[0] == 3 else 1)" >nul 2>nul
if not errorlevel 1 goto :use_py
goto :no_python

:use_python
set "PYCMD=python"
goto :python_ok

:use_py
set "PYCMD=py -3"
goto :python_ok

:no_python
echo [HATA] Python 3 bulunamadi!
echo https://www.python.org/downloads/ adresinden Python 3 indirip kur.
echo Kurulum sirasinda "Add Python to PATH" kutusunu isaretle.
echo.
pause
exit /b 1

:python_ok
echo [OK] Python: %PYCMD%
%PYCMD% --version
echo.

REM 2. pywebview kontrolu ve kurulumu
%PYCMD% -c "import webview" >nul 2>nul
if not errorlevel 1 goto :webview_ok
echo [1/2] pywebview kuruluyor, lutfen bekle...
%PYCMD% -m pip install --upgrade pywebview
if errorlevel 1 goto :webview_fail
goto :webview_ok

:webview_fail
echo.
echo [HATA] pywebview kurulamadi.
echo Internet baglantini kontrol edip tekrar dene.
pause
exit /b 1

:webview_ok
echo [1/2] pywebview hazir.

REM 3. mpv veya VLC kontrolu
%PYCMD% -c "import extractor, sys; t, p = extractor.find_player(); print('      Oynatici:', t, p); sys.exit(0 if t else 1)"
if not errorlevel 1 goto :player_ok

echo [2/2] mpv veya VLC bulunamadi.
echo winget ile mpv kurulmasi onerilir - en akici ve donanim hizlandirmali.
set "INSTALL_MPV="
set /p INSTALL_MPV="Simdi mpv kurulsun mu? E/H: "
if /i "%INSTALL_MPV%"=="E" goto :install_mpv
goto :skip_mpv

:install_mpv
winget install --id shinchiro.mpv -e --accept-source-agreements --accept-package-agreements
if errorlevel 1 echo [UYARI] winget ile mpv kurulamadi. https://mpv.io/installation/ adresinden elle kurabilirsin.
goto :player_ok

:skip_mpv
echo [UYARI] Oynatici olmadan video acilmaz. Sonra mpv veya VLC kurabilirsin.

:player_ok
echo.
echo [OK] Pencere aciliyor...
echo Izlerken bu siyah pencereyi kapatma, simge durumuna kucultebilirsin.
echo.
%PYCMD% FilmIzle.py
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" echo [HATA] Uygulama hata kodu ile kapandi: %RC%
pause
exit /b %RC%
