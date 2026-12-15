@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"
echo ============================================================
echo 见山 iOS 版：一键上传 GitHub 并触发云端编译 IPA
echo ============================================================
where python >nul 2>nul
if not errorlevel 1 goto usepython
where py >nul 2>nul
if not errorlevel 1 goto usepy
echo.
echo 未检测到 Python。请先安装 Python 3（https://www.python.org/downloads/，
echo 安装时勾选 Add python.exe to PATH），然后重新双击本文件。
goto done
:usepython
python upload_and_build.py %*
goto done
:usepy
py -3 upload_and_build.py %*
:done
echo.
pause
