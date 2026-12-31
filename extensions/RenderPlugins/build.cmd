@echo off
setlocal
rem Run from an x64 MSVC developer prompt. See README for prerequisites.
if "%OUT%"=="" exit /b 8
if "%DEPS%"=="" exit /b 9
if "%LIBS%"=="" exit /b 10
if not exist "%OUT%" mkdir "%OUT%"
cd /d "%OUT%" || exit /b 11
set "TMP=%CD%"
set "TEMP=%CD%"
set "TMPDIR=%CD%"
set "SRC=%~dp0"
set "CFLAGS=/nologo /c /std:c++latest /EHsc /O2 /MD /utf-8 /Zi /FS /permissive- /Zc:preprocessor /bigobj /wd4005 /W3 /DWINVER=0x0601 /D_WIN32_WINNT=0x0601 /DENABLE_SKYRIM_SE=1 /DENABLE_SKYRIM_AE=1 /DHAS_SKYRIM_MULTI_TARGETING=1 /DSKSE_SUPPORT_XBYAK=1 /DNOMINMAX /DNDEBUG /DSPDLOG_COMPILED_LIB /DSPDLOG_FMT_EXTERNAL /I "%DEPS%\CommonLibSSE-NG\include" /I "%DEPS%\directxtk\Inc" /I "%DEPS%\directxmath\Inc" /I "%DEPS%\rapidcsv\src" /I "%DEPS%\xbyak" /I "%DEPS%\fmt\include" /I "%DEPS%\spdlog\include" /I "%SRC%include""
if /i "%~1"=="effect" goto effect
call :module CSRenderHost host
if errorlevel 1 exit /b 1
if /i "%~1"=="host" exit /b 0
:effect
call :module QuantumShatterFX effect
exit /b %errorlevel%

:module
cl %CFLAGS% /Fo:%1.obj /Fd:%1-build.pdb "%SRC%%2\main.cpp" > %1-compile.log 2>&1
if errorlevel 1 (type %1-compile.log & exit /b 2)
link /nologo /DLL /DEBUG:FULL /OPT:REF /OPT:ICF /OUT:%1.dll /PDBALTPATH:%1.pdb /PDB:%1.pdb /IMPLIB:%1.lib ^
 %1.obj /LIBPATH:"%LIBS%" /LIBPATH:"%LIBS%\fmt" /LIBPATH:"%LIBS%\spdlog" ^
 CommonLibSSE.lib fmt.lib spdlog.lib user32.lib advapi32.lib shell32.lib ole32.lib windowscodecs.lib bcrypt.lib WINMM.lib Version.lib Dbghelp.lib d3d11.lib dxgi.lib dxguid.lib d3dcompiler.lib > %1-link.log 2>&1
if errorlevel 1 (type %1-link.log & exit /b 3)
echo Built %1.dll
exit /b 0
