@echo off
rem ===========================================================================
rem  ef-migrate.bat - EF Core migration manager for solutions with multiple DbContexts
rem
rem  Configuration is read from env files next to this script (see ef-migrate.env):
rem     ef-migrate.env                 base settings (commit this)
rem     ef-migrate.<ENV>.env           per-environment overrides   (-e <ENV>)
rem     ef-migrate.local.env           local machine overrides/secrets (git-ignore)
rem     ef-migrate.<ENV>.local.env     local per-environment secrets   (git-ignore)
rem
rem  Run without arguments for the interactive menu, or "ef-migrate help" for CLI usage.
rem ===========================================================================
setlocal EnableExtensions DisableDelayedExpansion

set "SCRIPT_DIR=%~dp0"
set "SELF=%~f0"
set "RC=0"
set "PUSHED=0"

set "CMD="
set "ARG1="
set "ARG2="
set "OPT_ENV="
set "OPT_CTX="
set "OPT_CONFIG="
set "OPT_YES=0"
set "OPT_DRYRUN=0"
set "OPT_VERBOSE=0"
set "OPT_FORCE=0"
set "OPT_NOBUILD=0"
set "PASSTHRU="

rem ---------------------------------------------------------------------------
rem  Argument parsing
rem ---------------------------------------------------------------------------
:parse
if "%~1"=="" goto parsed
if /i "%~1"=="-e"          goto opt_env
if /i "%~1"=="--env"       goto opt_env
if /i "%~1"=="-c"          goto opt_ctx
if /i "%~1"=="--context"   goto opt_ctx
if /i "%~1"=="--config"    goto opt_config
if /i "%~1"=="-y"          ( set "OPT_YES=1"     & shift & goto parse )
if /i "%~1"=="--yes"       ( set "OPT_YES=1"     & shift & goto parse )
if /i "%~1"=="-n"          ( set "OPT_DRYRUN=1"  & shift & goto parse )
if /i "%~1"=="--dry-run"   ( set "OPT_DRYRUN=1"  & shift & goto parse )
if /i "%~1"=="-v"          ( set "OPT_VERBOSE=1" & shift & goto parse )
if /i "%~1"=="--verbose"   ( set "OPT_VERBOSE=1" & shift & goto parse )
if /i "%~1"=="-f"          ( set "OPT_FORCE=1"   & shift & goto parse )
if /i "%~1"=="--force"     ( set "OPT_FORCE=1"   & shift & goto parse )
if /i "%~1"=="--no-build"  ( set "OPT_NOBUILD=1" & shift & goto parse )
if /i "%~1"=="-i"          ( set "CMD=menu"      & shift & goto parse )
if /i "%~1"=="--menu"      ( set "CMD=menu"      & shift & goto parse )
if /i "%~1"=="-h"          ( set "CMD=help"      & shift & goto parse )
if /i "%~1"=="--help"      ( set "CMD=help"      & shift & goto parse )
if    "%~1"=="/?"          ( set "CMD=help"      & shift & goto parse )
if    "%~1"=="--"          ( shift & goto collect_passthru )
set "_tok=%~1"
if "%_tok:~0,1%"=="-" (
    call :fail "Unknown option: %~1"
    set "RC=2"
    goto end
)
if not defined CMD  ( set "CMD=%~1"  & shift & goto parse )
if not defined ARG1 ( set "ARG1=%~1" & shift & goto parse )
if not defined ARG2 ( set "ARG2=%~1" & shift & goto parse )
call :fail "Unexpected argument: %~1"
set "RC=2"
goto end

:opt_env
if "%~2"=="" ( call :fail "Option %~1 requires a value." & set "RC=2" & goto end )
set "OPT_ENV=%~2"
shift
shift
goto parse

:opt_ctx
if "%~2"=="" ( call :fail "Option %~1 requires a value." & set "RC=2" & goto end )
set "OPT_CTX=%~2"
shift
shift
goto parse

:opt_config
if "%~2"=="" ( call :fail "Option %~1 requires a value." & set "RC=2" & goto end )
set "OPT_CONFIG=%~2"
shift
shift
goto parse

:collect_passthru
if "%~1"=="" goto parsed
set PASSTHRU=%PASSTHRU% %1
shift
goto collect_passthru

:parsed
if not defined CMD set "CMD=menu"
if /i "%CMD%"=="help" goto cmd_help
if /i "%CMD%"=="menu" goto cmd_menu

set "KNOWN=0"
for %%K in (menu add remove update list script bundle check info drop contexts config tool) do if /i "%%K"=="%CMD%" set "KNOWN=1"
if "%KNOWN%"=="0" (
    call :fail "Unknown command: %CMD%"
    echo Run "ef-migrate help" for usage.
    set "RC=2"
    goto end
)

rem ---------------------------------------------------------------------------
rem  Load configuration and move to the working directory
rem ---------------------------------------------------------------------------
call :load_config
if errorlevel 1 ( set "RC=1" & goto end )

pushd "%CONFIG_DIR%" || ( call :fail "Cannot enter %CONFIG_DIR%" & set "RC=1" & goto end )
set "PUSHED=1"
if defined ROOT_DIR cd /d "%ROOT_DIR%" 2>nul || ( call :fail "ROOT_DIR not found: %ROOT_DIR%" & set "RC=1" & goto end )

call :apply_defaults

if /i "%CMD%"=="tool"   goto cmd_tool

call :check_contexts_defined
if errorlevel 1 ( set "RC=1" & goto end )

if /i "%CMD%"=="config" goto cmd_config

call :select_contexts
if errorlevel 1 ( set "RC=1" & goto end )

call :check_prereqs
if errorlevel 1 ( set "RC=1" & goto end )

call :print_header
goto cmd_%CMD%


rem ===========================================================================
rem  Commands
rem ===========================================================================

:cmd_add
if not defined ARG1 (
    call :fail "Missing migration name. Usage: ef-migrate add MigrationName [-c context]"
    set "RC=2"
    goto end
)
set "MIGRATION_NAME=%ARG1%"
call :build_once || ( set "RC=1" & goto end )
call :for_each_context add
goto finish

:cmd_remove
if "%OPT_FORCE%"=="1" goto remove_confirm
if "%IS_PROTECTED%"=="1" goto remove_confirm
goto remove_run
:remove_confirm
call :confirm "Remove the LAST migration of [%SELECTED_CONTEXTS% ] in env '%ENV_NAME%'?" || ( set "RC=1" & goto end )
:remove_run
call :build_once || ( set "RC=1" & goto end )
call :for_each_context remove
goto finish

:cmd_update
if defined ARG1 if %SEL_COUNT% GTR 1 (
    call :fail "A target migration needs exactly one context. Use -c to pick one."
    set "RC=2"
    goto end
)
set "UPDATE_TARGET="
if defined ARG1 set UPDATE_TARGET="%ARG1%"
if defined ARG1 goto update_confirm
if "%IS_PROTECTED%"=="1" goto update_confirm
goto update_run
:update_confirm
set "_what=latest"
if defined ARG1 set "_what=%ARG1%"
call :confirm "Update database(s) for [%SELECTED_CONTEXTS% ] to '%_what%' in env '%ENV_NAME%'?" || ( set "RC=1" & goto end )
:update_run
call :build_once || ( set "RC=1" & goto end )
call :for_each_context update
goto finish

:cmd_list
call :build_once || ( set "RC=1" & goto end )
call :for_each_context list
goto finish

:cmd_check
call :build_once || ( set "RC=1" & goto end )
call :for_each_context check
goto finish

:cmd_info
call :build_once || ( set "RC=1" & goto end )
call :for_each_context info
goto finish

:cmd_script
if defined ARG1 if %SEL_COUNT% GTR 1 (
    call :fail "FROM/TO migrations need exactly one context. Use -c to pick one."
    set "RC=2"
    goto end
)
set "SCRIPT_RANGE="
if defined ARG1 set SCRIPT_RANGE="%ARG1%"
if defined ARG2 set SCRIPT_RANGE=%SCRIPT_RANGE% "%ARG2%"
call :timestamp
if not "%OPT_DRYRUN%"=="1" if not exist "%SCRIPT_OUTPUT_DIR%\" mkdir "%SCRIPT_OUTPUT_DIR%"
call :build_once || ( set "RC=1" & goto end )
call :for_each_context script
goto finish

:cmd_bundle
if not "%OPT_DRYRUN%"=="1" if not exist "%BUNDLE_OUTPUT_DIR%\" mkdir "%BUNDLE_OUTPUT_DIR%"
call :build_once || ( set "RC=1" & goto end )
call :for_each_context bundle
goto finish

:cmd_drop
if "%IS_PROTECTED%"=="1" (
    call :confirm_typed "DROP database(s) for [%SELECTED_CONTEXTS% ] in PROTECTED env '%ENV_NAME%'." || ( set "RC=1" & goto end )
) else (
    call :confirm "DROP database(s) for [%SELECTED_CONTEXTS% ] in env '%ENV_NAME%'? This cannot be undone." || ( set "RC=1" & goto end )
)
call :for_each_context drop
goto finish

:cmd_contexts
rem Lists DbContext types found in each distinct project used by the configured contexts.
set "_seen="
for %%C in (%SELECTED_CONTEXTS%) do call :contexts_one "%%~C"
goto end

:contexts_one
call :resolve_context "%~1" || exit /b 1
for %%S in (%_seen%) do if /i "%%~S"=="%C_PROJECT%" exit /b 0
set _seen=%_seen% "%C_PROJECT%"
echo.
echo === DbContexts in %C_PROJECT% ===
set EF_CMD=dbcontext list --project "%C_PROJECT%" --startup-project "%C_STARTUP%"
if "%NO_BUILD_EFFECTIVE%"=="1" set EF_CMD=%EF_CMD% --no-build
call :ef
if errorlevel 1 set "RC=1"
exit /b 0

:cmd_tool
if exist ".config\dotnet-tools.json" (
    echo Local tool manifest found - restoring tools...
    call :run dotnet tool restore
    if errorlevel 1 set "RC=1"
    goto end
)
set "_ver="
if defined EF_TOOL_VERSION set "_ver=--version %EF_TOOL_VERSION%"
echo Installing/updating dotnet-ef as a global tool...
if "%OPT_DRYRUN%"=="1" (
    echo   ^> dotnet tool update --global dotnet-ef %_ver%
    goto end
)
dotnet tool update --global dotnet-ef %_ver%
if errorlevel 1 dotnet tool install --global dotnet-ef %_ver%
if errorlevel 1 set "RC=1"
goto end

:cmd_config
echo.
echo Config files     : %LOADED_FILES%
echo Environment      : %ENV_NAME%
echo ASPNETCORE_ENV   : %ASPNETCORE_ENVIRONMENT%
echo Protected env    : %IS_PROTECTED%
echo Working dir      : %CD%
echo Configuration    : %CONFIGURATION%
echo Build once       : %BUILD_ONCE%   target: %BUILD_TARGET%
echo Contexts         : %CONTEXTS%
echo Default context  : %DEFAULT_CONTEXT%
for %%C in (%CONTEXTS%) do call :print_context "%%~C"
echo.
goto end

:print_context
call :resolve_context "%~1"
echo.
echo   [%~1]
echo     DbContext       : %C_NAME%
echo     Project         : %C_PROJECT%
echo     Startup project : %C_STARTUP%
if defined C_OUTPUT_DIR echo     Output dir      : %C_OUTPUT_DIR%
if defined C_NAMESPACE  echo     Namespace       : %C_NAMESPACE%
if defined C_CONNECTION echo     Connection      : [set - hidden]
exit /b 0


rem ===========================================================================
rem  Per-context actions (called by :for_each_context with C_* resolved)
rem ===========================================================================

:do_add
set _a=%C_ARGS%
if defined C_OUTPUT_DIR set _a=%_a% --output-dir "%C_OUTPUT_DIR%"
if defined C_NAMESPACE  set _a=%_a% --namespace "%C_NAMESPACE%"
set EF_CMD=migrations add "%MIGRATION_NAME%" %_a%
call :ef
exit /b

:do_remove
set EF_CMD=migrations remove %C_ARGS%
if "%OPT_FORCE%"=="1" set EF_CMD=%EF_CMD% --force
call :ef
exit /b

:do_update
set EF_CMD=database update %UPDATE_TARGET% %C_ARGS%
call :use_connection
call :ef
exit /b

:do_list
set EF_CMD=migrations list %C_ARGS%
call :use_connection
call :ef
exit /b

:do_check
set EF_CMD=migrations has-pending-model-changes %C_ARGS%
call :ef
exit /b

:do_info
set EF_CMD=dbcontext info %C_ARGS%
call :ef
exit /b

:do_script
set "_envtag="
if defined ENV_NAME set "_envtag=%ENV_NAME%_"
set "_out=%SCRIPT_OUTPUT_DIR%\%C_ALIAS%_%_envtag%%TS%.sql"
for %%O in ("%_out%") do set "_out=%%~fO"
set EF_CMD=migrations script %SCRIPT_RANGE% %C_ARGS% --output "%_out%"
if /i "%SCRIPT_IDEMPOTENT%"=="true" set EF_CMD=%EF_CMD% --idempotent
call :ef
if not errorlevel 1 echo   Script: %_out%
exit /b

:do_bundle
set "_ext=.exe"
if defined BUNDLE_RUNTIME if /i not "%BUNDLE_RUNTIME:~0,3%"=="win" set "_ext="
set "_out=%BUNDLE_OUTPUT_DIR%\efbundle-%C_ALIAS%%_ext%"
for %%O in ("%_out%") do set "_out=%%~fO"
set EF_CMD=migrations bundle %C_ARGS% --output "%_out%" --force
if defined BUNDLE_RUNTIME set EF_CMD=%EF_CMD% --target-runtime "%BUNDLE_RUNTIME%"
if /i "%BUNDLE_SELF_CONTAINED%"=="true" set EF_CMD=%EF_CMD% --self-contained
call :ef
if not errorlevel 1 echo   Bundle: %_out%
exit /b

:do_drop
set EF_CMD=database drop --force %C_ARGS%
call :ef
exit /b


rem ===========================================================================
rem  Helpers
rem ===========================================================================

rem --- Load base + layered env files ----------------------------------------
:load_config
rem Default config = <script name>.env, e.g. ef-migrate.bat -> ef-migrate.env
if not defined OPT_CONFIG set "OPT_CONFIG=%SCRIPT_DIR%%~n0.env"
for %%F in ("%OPT_CONFIG%") do (
    set "CONFIG_FILE=%%~fF"
    set "CONFIG_DIR=%%~dpF"
    set "CONFIG_STEM=%%~dpnF"
    set "CONFIG_NAME=%%~nF"
    set "CONFIG_EXT=%%~xF"
)
set "LOADED_FILES="
rem Environment selection priority: -e  >  MIGRATE_ENV from the OS  >  MIGRATE_ENV in base file
set "_OS_MIGRATE_ENV=%MIGRATE_ENV%"
call :load_env_file "%CONFIG_FILE%" required || exit /b 1
set "ENV_NAME=%OPT_ENV%"
if not defined ENV_NAME set "ENV_NAME=%_OS_MIGRATE_ENV%"
if not defined ENV_NAME set "ENV_NAME=%MIGRATE_ENV%"
if defined ENV_NAME (
    if not exist "%CONFIG_STEM%.%ENV_NAME%%CONFIG_EXT%" if defined OPT_ENV call :warn "No file %CONFIG_STEM%.%ENV_NAME%%CONFIG_EXT% - using base settings only."
    call :load_env_file "%CONFIG_STEM%.%ENV_NAME%%CONFIG_EXT%" optional
)
call :load_env_file "%CONFIG_STEM%.local%CONFIG_EXT%" optional
if defined ENV_NAME call :load_env_file "%CONFIG_STEM%.%ENV_NAME%.local%CONFIG_EXT%" optional
set "MIGRATE_ENV=%ENV_NAME%"
rem Make the app's design-time host see the same environment.
if defined ENV_NAME if not defined APP_ENVIRONMENT set "APP_ENVIRONMENT=%ENV_NAME%"
if defined APP_ENVIRONMENT set "ASPNETCORE_ENVIRONMENT=%APP_ENVIRONMENT%"
if defined APP_ENVIRONMENT set "DOTNET_ENVIRONMENT=%APP_ENVIRONMENT%"
exit /b 0

:load_env_file
rem %1 = file, %2 = required|optional
if exist "%~1" goto lef_read
if /i "%~2"=="required" (
    call :fail "Config file not found: %~1"
    exit /b 1
)
exit /b 0
:lef_read
rem KEY=VALUE per line; '#' starts a comment line; surrounding quotes on VALUE are stripped.
for /f "usebackq eol=# tokens=1,* delims==" %%A in ("%~1") do set "%%A=%%~B"
set LOADED_FILES=%LOADED_FILES% "%~nx1"
exit /b 0

rem --- Defaults for optional settings --------------------------------------
:apply_defaults
if not defined CONFIGURATION     set "CONFIGURATION=Debug"
if not defined SCRIPT_OUTPUT_DIR set "SCRIPT_OUTPUT_DIR=artifacts\sql"
if not defined BUNDLE_OUTPUT_DIR set "BUNDLE_OUTPUT_DIR=artifacts\bundles"
if not defined SCRIPT_IDEMPOTENT set "SCRIPT_IDEMPOTENT=true"
if not defined CONTINUE_ON_ERROR set "CONTINUE_ON_ERROR=false"
if not defined BUILD_ONCE        set "BUILD_ONCE=true"
set "NO_BUILD_EFFECTIVE=%OPT_NOBUILD%"
if /i "%NO_BUILD%"=="true" set "NO_BUILD_EFFECTIVE=1"
set "IS_PROTECTED=0"
if defined ENV_NAME for %%P in (%PROTECTED_ENVS%) do if /i "%%~P"=="%ENV_NAME%" set "IS_PROTECTED=1"
exit /b 0

rem --- Read CTX_<alias>_<key> safely (no re-expansion of ^ or %%) -----------
:ctx_get
rem %1 = alias, %2 = key, %3 = output variable
setlocal EnableDelayedExpansion
set "_v=!CTX_%~1_%~2!"
endlocal & set "%~3=%_v%"
exit /b 0

rem --- Resolve all settings for one context into C_* -------------------------
:resolve_context
set "C_ALIAS=%~1"
call :ctx_get "%C_ALIAS%" NAME C_NAME
if not defined C_NAME set "C_NAME=%C_ALIAS%"
call :ctx_get "%C_ALIAS%" PROJECT C_PROJECT
if not defined C_PROJECT set "C_PROJECT=%PROJECT%"
call :ctx_get "%C_ALIAS%" STARTUP_PROJECT C_STARTUP
if not defined C_STARTUP set "C_STARTUP=%STARTUP_PROJECT%"
if not defined C_STARTUP set "C_STARTUP=%C_PROJECT%"
call :ctx_get "%C_ALIAS%" OUTPUT_DIR C_OUTPUT_DIR
call :ctx_get "%C_ALIAS%" NAMESPACE C_NAMESPACE
call :ctx_get "%C_ALIAS%" CONNECTION C_CONNECTION
if not defined C_PROJECT (
    call :fail "No project for context '%C_ALIAS%'. Set PROJECT or CTX_%C_ALIAS%_PROJECT."
    exit /b 1
)
set C_ARGS=--context "%C_NAME%" --project "%C_PROJECT%" --startup-project "%C_STARTUP%" --configuration "%CONFIGURATION%"
if defined FRAMEWORK set C_ARGS=%C_ARGS% --framework "%FRAMEWORK%"
if defined RUNTIME   set C_ARGS=%C_ARGS% --runtime "%RUNTIME%"
if "%NO_BUILD_EFFECTIVE%"=="1" set C_ARGS=%C_ARGS% --no-build
if "%OPT_VERBOSE%"=="1" set C_ARGS=%C_ARGS% --verbose
exit /b 0

rem --- Context selection ------------------------------------------------------
:check_contexts_defined
if defined CONTEXTS exit /b 0
call :fail "CONTEXTS is not set. Add e.g. CONTEXTS=app,identity to %CONFIG_FILE%"
exit /b 1

:select_contexts
set "_sel=%OPT_CTX%"
if not defined _sel set "_sel=%DEFAULT_CONTEXT%"
if not defined _sel set "_sel=all"
if /i "%_sel%"=="all" set "_sel=%CONTEXTS%"
set "SELECTED_CONTEXTS="
set "SEL_ERR=0"
for %%S in (%_sel%) do call :match_context "%%~S"
if "%SEL_ERR%"=="1" exit /b 1
set "SEL_COUNT=0"
for %%S in (%SELECTED_CONTEXTS%) do set /a SEL_COUNT+=1
if "%SEL_COUNT%"=="0" ( call :fail "No contexts selected." & exit /b 1 )
exit /b 0

:match_context
rem Accepts an alias or a DbContext class name.
set "_m="
for %%A in (%CONTEXTS%) do if /i "%%~A"=="%~1" set "_m=%%~A"
if not defined _m for %%A in (%CONTEXTS%) do call :match_by_name "%%~A" "%~1"
if defined _m goto match_found
call :fail "Unknown context '%~1'. Known aliases: %CONTEXTS%"
set "SEL_ERR=1"
exit /b 1
:match_found
for %%X in (%SELECTED_CONTEXTS%) do if /i "%%~X"=="%_m%" exit /b 0
set "SELECTED_CONTEXTS=%SELECTED_CONTEXTS% %_m%"
exit /b 0

:match_by_name
if defined _m exit /b 0
call :ctx_get "%~1" NAME _n
if not defined _n exit /b 0
if /i "%_n%"=="%~2" set "_m=%~1"
rem Also match the short class name of a fully-qualified NAME (Ns.Sub.AppDbContext -> AppDbContext)
for %%N in ("%_n%") do if /i "%%~xN"==".%~2" set "_m=%~1"
exit /b 0

rem --- Loop over selected contexts --------------------------------------------
:for_each_context
set "LOOP_ACTION=%~1"
set "STOP=0"
set "OK_COUNT=0"
set "FAIL_COUNT=0"
set "SKIP_COUNT=0"
set "FAILED_LIST="
for %%C in (%SELECTED_CONTEXTS%) do call :run_one "%%~C"
exit /b 0

:run_one
if "%STOP%"=="1" ( set /a SKIP_COUNT+=1 & exit /b 0 )
set "EF_CONN_ARG="
set "EF_CONN_SHOWN="
call :resolve_context "%~1"
if errorlevel 1 goto run_one_failed
echo.
echo === [%~1] %C_NAME% ===
call :do_%LOOP_ACTION%
if errorlevel 1 goto run_one_failed
set /a OK_COUNT+=1
exit /b 0
:run_one_failed
set /a FAIL_COUNT+=1
set "FAILED_LIST=%FAILED_LIST% %~1"
call :fail "[%~1] %LOOP_ACTION% failed."
if /i not "%CONTINUE_ON_ERROR%"=="true" set "STOP=1"
exit /b 0

rem --- Run dotnet ef with EF_CMD (+ optional connection and extra args) -------
:ef
set "_tail="
if defined EF_EXTRA_ARGS set "_tail=%EF_EXTRA_ARGS%"
if defined PASSTHRU set "_tail=%_tail%%PASSTHRU%"
echo   ^> dotnet ef %EF_CMD% %EF_CONN_SHOWN% %_tail%
if "%OPT_DRYRUN%"=="1" exit /b 0
dotnet ef %EF_CMD% %EF_CONN_ARG% %_tail%
exit /b

:use_connection
if not defined C_CONNECTION exit /b 0
set EF_CONN_ARG=--connection "%C_CONNECTION%"
set EF_CONN_SHOWN=--connection "***"
exit /b 0

:run
echo   ^> %*
if "%OPT_DRYRUN%"=="1" exit /b 0
%*
exit /b

rem --- Build once before looping over several contexts ------------------------
:build_once
if "%NO_BUILD_EFFECTIVE%"=="1" exit /b 0
if /i not "%BUILD_ONCE%"=="true" exit /b 0
if %SEL_COUNT% LSS 2 exit /b 0
set "_bt=%BUILD_TARGET%"
if not defined _bt set "_bt=%STARTUP_PROJECT%"
if not defined _bt exit /b 0
echo.
echo === Building %_bt% [%CONFIGURATION%] ===
set _bargs="%_bt%" --configuration "%CONFIGURATION%" --nologo
if defined FRAMEWORK set _bargs=%_bargs% --framework "%FRAMEWORK%"
if defined RUNTIME   set _bargs=%_bargs% --runtime "%RUNTIME%"
call :run dotnet build %_bargs%
if errorlevel 1 ( call :fail "Build failed." & exit /b 1 )
set "NO_BUILD_EFFECTIVE=1"
exit /b 0

rem --- Prerequisites ----------------------------------------------------------
:check_prereqs
if "%OPT_DRYRUN%"=="1" exit /b 0
where dotnet >nul 2>&1 || ( call :fail "dotnet SDK not found on PATH." & exit /b 1 )
dotnet ef --version >nul 2>&1 || ( call :fail "dotnet-ef is not available. Run: ef-migrate tool" & exit /b 1 )
exit /b 0

rem --- Prompts ----------------------------------------------------------------
:confirm
if "%OPT_YES%"=="1" exit /b 0
set "_ans="
set /p "_ans=%~1 [y/N]: "
if /i "%_ans%"=="y"   exit /b 0
if /i "%_ans%"=="yes" exit /b 0
echo Aborted.
exit /b 1

:confirm_typed
if "%OPT_YES%"=="1" exit /b 0
echo %~1
set "_ans="
set /p "_ans=Type the environment name to confirm: "
if "%_ans%"=="%ENV_NAME%" exit /b 0
echo Aborted.
exit /b 1

rem --- Misc ------------------------------------------------------------------
:timestamp
set "TS="
for /f "usebackq delims=" %%T in (`powershell -NoProfile -NonInteractive -Command "Get-Date -Format yyyyMMdd_HHmmss" 2^>nul`) do set "TS=%%T"
if not defined TS set "TS=%RANDOM%%RANDOM%"
exit /b 0

:print_header
echo.
echo Command    : %CMD%
echo Environment: %ENV_NAME%
echo Contexts   : %SELECTED_CONTEXTS%
if "%OPT_DRYRUN%"=="1" echo Mode       : DRY RUN - nothing will be executed
exit /b 0

:fail
>&2 echo [ERROR] %~1
exit /b 1

:warn
>&2 echo [WARN] %~1
exit /b 0

:finish
echo.
echo Done: %OK_COUNT% succeeded, %FAIL_COUNT% failed, %SKIP_COUNT% skipped.
if not "%FAIL_COUNT%"=="0" echo Failed:%FAILED_LIST%
if not "%FAIL_COUNT%"=="0" set "RC=1"
goto end

rem ===========================================================================
rem  Interactive menu  (ef-migrate  /  ef-migrate -e ENV  /  ef-migrate menu)
rem  Arrow keys + Enter, or a single hotkey per step; each action runs this script again with
rem  the matching CLI arguments, so menu and CLI behave identically.
rem ===========================================================================
:cmd_menu
set "I_ENV=%OPT_ENV%"
set "I_LAST=1"

:menu_loop
setlocal
set "OPT_ENV=%I_ENV%"
call :load_config
if errorlevel 1 goto menu_fatal
set "I_ENV=%ENV_NAME%"
pushd "%CONFIG_DIR%" || goto menu_fatal
if defined ROOT_DIR cd /d "%ROOT_DIR%" 2>nul || ( call :fail "ROOT_DIR not found: %ROOT_DIR%" & popd & goto menu_fatal )
call :apply_defaults
call :check_contexts_defined || ( popd & goto menu_fatal )
set "I_CMD="
set "I_ARG1="
set "I_CTX="
set "I_FORCE=0"
set "I_NOBUILD=0"
set "I_CONFIRM=0"

cls
title EF Migrations - %ENV_NAME%
echo  ======================================================
echo    ef-migrate  -  EF Core migrations
echo  ======================================================
echo    Environment : %ENV_NAME%
if "%IS_PROTECTED%"=="1" echo                  ** PROTECTED - changes need confirmation **
echo    Contexts    : %CONTEXTS%
echo    Config      : %LOADED_FILES%
echo  ======================================================

call :menu_reset
call :mi update   "Update database"
call :mi add      "Add migration"
call :mi list     "List migrations"
call :mi remove   "Remove last migration"
call :mi script   "Generate SQL script"
call :mi bundle   "Build migration bundle"
call :mi check    "Check for model changes without a migration"
call :mi info     "DbContext info"
call :mi contexts "Discover DbContext classes"
call :mi drop     "Drop database"
call :mi config   "Show configuration"
call :mi tool     "Install / restore dotnet-ef"
call :mi env      "Change environment"
set "M_BACK=Quit"
set "M_DEFAULT=%I_LAST%"
call :menu_show "What do you want to do?"
if not defined MENU_VAL goto menu_quit
set "I_LAST=%MENU_IDX%"
set "I_CMD=%MENU_VAL%"
goto mstep_%I_CMD%

:mstep_env
call :menu_reset
set "_envlist= "
call :discover_envs
set "M_BACK=Back"
call :menu_show "Select environment"
if defined MENU_VAL set "I_ENV=%MENU_VAL%"
goto menu_next

:mstep_add
call :pick_context all || goto menu_next
call :ask_name || goto menu_next
set "I_ARG1=%I_NAME%"
goto menu_run

:mstep_update
call :pick_context all || goto menu_next
if "%SEL_COUNT%"=="1" call :pick_migration update || goto menu_next
set "I_CONFIRM=1"
goto menu_run

:mstep_remove
call :pick_context all || goto menu_next
call :menu_reset
call :mi files "Remove the migration files only"
call :mi force "Also revert it in the database if it is applied"
call :menu_show "Remove last migration of [%I_CTX%]"
if not defined MENU_VAL goto menu_next
if "%MENU_VAL%"=="force" set "I_FORCE=1"
set "I_CONFIRM=1"
goto menu_run

:mstep_script
call :pick_context all || goto menu_next
if "%SEL_COUNT%"=="1" call :pick_migration script || goto menu_next
goto menu_run

:mstep_drop
call :pick_context all || goto menu_next
if not "%IS_PROTECTED%"=="1" goto mstep_drop_ok
call :confirm_typed "You are about to DROP database(s) for [%I_CTX%] in PROTECTED env '%ENV_NAME%'." || goto menu_pause
:mstep_drop_ok
set "I_CONFIRM=1"
goto menu_run

:mstep_list
:mstep_bundle
:mstep_check
:mstep_info
call :pick_context all || goto menu_next
goto menu_run

:mstep_contexts
set "I_CTX=all"
goto menu_run

:mstep_config
:mstep_tool
goto menu_run

:menu_run
set I_ARGS=%I_CMD%
if defined I_ARG1 set I_ARGS=%I_ARGS% "%I_ARG1%"
set I_ARGS=%I_ARGS% --config "%CONFIG_FILE%"
if defined I_ENV set I_ARGS=%I_ARGS% -e "%I_ENV%"
if defined I_CTX set I_ARGS=%I_ARGS% -c "%I_CTX%"
if "%I_FORCE%"=="1"     set I_ARGS=%I_ARGS% -f
if "%I_NOBUILD%"=="1"   set I_ARGS=%I_ARGS% --no-build
if "%OPT_NOBUILD%"=="1" set I_ARGS=%I_ARGS% --no-build
if "%OPT_VERBOSE%"=="1" set I_ARGS=%I_ARGS% -v
if "%OPT_DRYRUN%"=="1"  set I_ARGS=%I_ARGS% -n
set I_ARGS=%I_ARGS% -y
if not "%I_CONFIRM%"=="1" goto menu_exec
echo.
echo  ------------------------------------------------------
echo    Action      : %I_CMD% %I_ARG1%
if "%I_FORCE%"=="1" echo    Force       : also revert in database
echo    Environment : %ENV_NAME%
echo    Context     : %I_CTX%
if "%IS_PROTECTED%"=="1" echo    WARNING     : %ENV_NAME% is a PROTECTED environment
echo  ------------------------------------------------------
call :menu_reset
call :mi run "Run"
call :mi dry "Dry run - only print the commands"
set "M_BACK=Cancel"
call :menu_show "Proceed?"
if not defined MENU_VAL goto menu_next
if "%MENU_VAL%"=="dry" set I_ARGS=%I_ARGS% -n

:menu_exec
echo.
call "%SELF%" %I_ARGS%
set "I_RC=%ERRORLEVEL%"
echo.
if "%I_RC%"=="0" echo  Finished successfully.
if not "%I_RC%"=="0" echo  Finished with errors - exit code %I_RC%.
:menu_pause
echo.
pause
:menu_next
popd
endlocal & set "I_ENV=%I_ENV%" & set "I_LAST=%I_LAST%"
goto menu_loop

:menu_quit
popd
endlocal
set "RC=0"
goto end

:menu_fatal
echo.
pause
endlocal
set "RC=1"
goto end

rem --- Menu helpers ----------------------------------------------------------
:menu_reset
set "M_COUNT=0"
set "M_BACK=Back"
set "M_DEFAULT="
exit /b 0

:mi
rem %1 = value, %2 = label   (max 35 items: keys 1-9, A-Z)
if %M_COUNT% GEQ 35 exit /b 0
set /a M_COUNT+=1
set "MV_%M_COUNT%=%~1"
set "M_%M_COUNT%=%~2"
exit /b 0

:menu_show
rem %1 = title. Result in MENU_VAL (empty = back/quit), MENU_IDX = item number.
rem Arrow-key UI uses the PowerShell block at the end of this file; falls back to CHOICE.
set "MENU_VAL="
set "MENU_IDX=0"
set "M_TITLE=%~1"
if /i "%MENU_STYLE%"=="keys" goto menu_show_keys
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $s = [IO.File]::ReadAllText($env:SELF) -split ('#'+'#PSMENU'+'#'+'#'); $r = & ([scriptblock]::Create($s[1])); exit ([int]($r | Select-Object -Last 1)) } catch { exit 255 }" 2>nul
set "_e=%ERRORLEVEL%"
if %_e% LSS 0 exit /b 1
if %_e% GTR %M_COUNT% goto menu_show_keys
if %_e% EQU 0 exit /b 1
set "MENU_IDX=%_e%"
call set "MENU_VAL=%%MV_%_e%%%"
exit /b 0

:menu_show_keys
set "_keys=123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
set "_k="
echo.
echo  %~1
echo.
for /l %%i in (1,1,%M_COUNT%) do call :menu_line %%i
echo    0. %M_BACK%
echo.
choice /c %_k%0 /n /m "  Select: "
set "_e=%ERRORLEVEL%"
if %_e% EQU 0 exit /b 1
if %_e% GTR %M_COUNT% exit /b 1
set "MENU_IDX=%_e%"
call set "MENU_VAL=%%MV_%_e%%%"
exit /b 0

:menu_line
set /a _p=%~1-1
call set "_key=%%_keys:~%_p%,1%%"
set "_k=%_k%%_key%"
call echo    %_key%. %%M_%~1%%
exit /b 0

:pick_context
rem %1 = all  -> offer "All contexts". Sets I_CTX and SEL_COUNT.
set "I_CTX="
set "SEL_COUNT=0"
for %%C in (%CONTEXTS%) do set /a SEL_COUNT+=1
if not "%SEL_COUNT%"=="1" goto pc_menu
for %%C in (%CONTEXTS%) do set "I_CTX=%%~C"
exit /b 0
:pc_menu
call :menu_reset
if /i "%~1"=="all" call :mi all "All contexts"
for %%C in (%CONTEXTS%) do call :mi_ctx "%%~C"
call :menu_show "Select DbContext"
if not defined MENU_VAL exit /b 1
set "I_CTX=%MENU_VAL%"
if /i not "%I_CTX%"=="all" set "SEL_COUNT=1"
exit /b 0

:mi_ctx
call :ctx_get "%~1" NAME _n
if not defined _n set "_n=%~1"
call :mi "%~1" "%~1  [%_n%]"
exit /b 0

:ask_name
echo.
set "I_NAME="
set /p "I_NAME=  Migration name (Enter = cancel): "
if not defined I_NAME exit /b 1
if not "%I_NAME: =%"=="%I_NAME%" (
    echo   Name cannot contain spaces.
    goto ask_name
)
exit /b 0

:pick_migration
rem %1 = update | script. Sets I_ARG1 (empty = latest / full script).
set "I_ARG1="
call :resolve_context "%I_CTX%" || exit /b 1
call :fetch_migrations %~1
call :menu_reset
if /i "%~1"=="update" call :mi "@latest" "Latest migration"
if /i "%~1"=="script" call :mi "@full"   "Full script - all migrations"
set /a _stop=MIG_COUNT-32
if %_stop% LSS 1 set "_stop=1"
if %MIG_COUNT% GTR 0 for /l %%i in (%MIG_COUNT%,-1,%_stop%) do call :mi_mig %%i %~1
if /i "%~1"=="update" if %MIG_COUNT% GTR 0 call :mi "0" "Revert ALL migrations"
if /i "%~1"=="update" call :menu_show "Migrate [%I_CTX%] to"
if /i "%~1"=="script" call :menu_show "SQL script for [%I_CTX%]"
if not defined MENU_VAL exit /b 1
if "%MENU_VAL:~0,1%"=="@" exit /b 0
set "I_ARG1=%MENU_VAL%"
exit /b 0

:mi_mig
call set "_id=%%MIG_%~1%%"
call set "_st=%%MIGS_%~1%%"
if /i "%~2"=="update" call :mi "%_id%" "To %_id% %_st%"
if /i "%~2"=="script" call :mi "%_id%" "After %_id% - up to latest"
exit /b 0

:fetch_migrations
rem Reads migration ids via "dotnet ef migrations list --prefix-output" into MIG_n / MIGS_n.
set "MIG_COUNT=0"
set "EF_CONN_ARG="
call :use_connection
echo.
echo   Reading migrations for [%C_ALIAS%] - building project, please wait...
if /i "%~1"=="update" for /f "tokens=1,2,*" %%a in ('dotnet ef migrations list %C_ARGS% %EF_CONN_ARG% --prefix-output 2^>nul') do if "%%a"=="data:" call :mig_add "%%b" "%%c"
if "%MIG_COUNT%"=="0" for /f "tokens=1,2,*" %%a in ('dotnet ef migrations list %C_ARGS% --no-connect --prefix-output 2^>nul') do if "%%a"=="data:" call :mig_add "%%b" "%%c"
if "%MIG_COUNT%"=="0" echo   No migrations found, or the project could not be built.
if not "%MIG_COUNT%"=="0" set "I_NOBUILD=1"
exit /b 0

:mig_add
set /a MIG_COUNT+=1
set "MIG_%MIG_COUNT%=%~1"
set "MIGS_%MIG_COUNT%=%~2"
exit /b 0

:discover_envs
rem Environments = ef-migrate.<ENV>.env files next to the base config, plus the current one.
for %%F in ("%CONFIG_STEM%.*%CONFIG_EXT%") do call :discover_one "%%~nF" "%%~xF"
if defined ENV_NAME call :mi_env "%ENV_NAME%"
exit /b 0

:discover_one
if /i not "%~2"=="%CONFIG_EXT%" exit /b 0
set "_b="
set "_x="
for %%G in ("%~1") do set "_b=%%~nG" & set "_x=%%~xG"
if /i not "%_b%"=="%CONFIG_NAME%" exit /b 0
if not defined _x exit /b 0
if /i "%_x%"==".local" exit /b 0
call :mi_env "%_x:~1%"
exit /b 0

:mi_env
set "_q=%~1"
call set "_t=%%_envlist: %_q% =%%"
if not "%_t%"=="%_envlist%" exit /b 0
set "_envlist=%_envlist%%~1 "
if /i not "%~1"=="%ENV_NAME%" ( call :mi "%~1" "%~1" & exit /b 0 )
call :mi "%~1" "%~1   - current"
set "M_DEFAULT=%M_COUNT%"
exit /b 0

:cmd_help
echo.
echo ef-migrate - EF Core migrations for multiple DbContexts
echo.
echo Usage: ef-migrate                      interactive menu
echo        ef-migrate COMMAND [ARGS] [OPTIONS] [-- EXTRA_DOTNET_EF_ARGS]
echo.
echo Commands:
echo   add NAME             Add a migration to each selected context
echo   remove               Remove the last migration (-f also reverts it in the DB)
echo   update [TARGET]      Apply migrations; TARGET = migration name, or 0 to revert all
echo   list                 List migrations and whether they are applied
echo   script [FROM] [TO]   Write a SQL script per context to SCRIPT_OUTPUT_DIR
echo   bundle               Build an efbundle executable per context to BUNDLE_OUTPUT_DIR
echo   check                Fail if the model has changes without a migration (EF Core 8+)
echo   info                 Show provider / database info for each context
echo   drop                 Drop the database (asks for confirmation)
echo   contexts             List DbContext classes found in the configured projects
echo   config               Show the resolved configuration
echo   tool                 Restore/install the dotnet-ef tool
echo   menu                 Interactive menu - the default when no command is given
echo   help                 Show this help
echo.
echo Options:
echo   -e, --env NAME       Environment: loads ef-migrate.NAME.env and sets ASPNETCORE_ENVIRONMENT
echo   -c, --context CTX    Alias or class name, "all", or a quoted list: -c "app identity"
echo       --config FILE    Base config file [default: ef-migrate.env next to this script]
echo   -y, --yes            Do not ask for confirmation
echo   -n, --dry-run        Print the commands without running them
echo   -f, --force          remove: also revert the migration if it was applied
echo       --no-build       Pass --no-build to dotnet ef
echo   -v, --verbose        Pass --verbose to dotnet ef
echo.
echo Examples:
echo   ef-migrate add AddOrders -c app
echo   ef-migrate update
echo   ef-migrate update -e Production -y
echo   ef-migrate update InitialCreate -c identity
echo   ef-migrate script -e Production
echo   ef-migrate list -c "app audit"
echo.
goto end

:end
if "%PUSHED%"=="1" popd
endlocal & exit /b %RC%

rem ===========================================================================
rem  Everything below is PowerShell used by :menu_show for arrow-key menus.
rem  cmd never runs it: every code path exits through :end above.
rem ===========================================================================
##PSMENU##
$ErrorActionPreference = 'Stop'
try {
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { return 255 }
    $keys  = '123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'
    $n     = [int]$env:M_COUNT
    $items = @()
    for ($i = 1; $i -le $n; $i++) {
        $items += ('{0}. {1}' -f $keys[$i - 1], [Environment]::GetEnvironmentVariable("M_$i"))
    }
    $items += ('0. ' + $env:M_BACK)
    $count = $items.Count
    $sel   = 0
    if ($env:M_DEFAULT) { $d = [int]$env:M_DEFAULT; if ($d -ge 1 -and $d -le $n) { $sel = $d - 1 } }

    $width = 0
    foreach ($it in $items) { if ($it.Length -gt $width) { $width = $it.Length } }
    $width = $width + 6
    $max = [Console]::WindowWidth - 1
    if ($width -gt $max) { $width = $max }
    $hint = '   Up/Down move   Enter select   Esc ' + $env:M_BACK.ToLower() + '   or press 1-9 / A-Z / 0'
    if ($hint.Length -gt $max) { $hint = $hint.Substring(0, $max) }

    Write-Host ''
    Write-Host (' ' + $env:M_TITLE)
    Write-Host ''
    for ($i = 0; $i -lt $count + 2; $i++) { Write-Host '' }
    $top = [Console]::CursorTop - ($count + 2)

    $draw = {
        for ($i = 0; $i -lt $count; $i++) {
            [Console]::SetCursorPosition(0, $top + $i)
            if ($i -eq $sel) { $line = '  > ' + $items[$i] } else { $line = '    ' + $items[$i] }
            if ($line.Length -gt $width) { $line = $line.Substring(0, $width) }
            $line = $line.PadRight($width)
            if ($i -eq $sel) { Write-Host $line -NoNewline -ForegroundColor Black -BackgroundColor Cyan }
            else             { Write-Host $line -NoNewline }
        }
        [Console]::SetCursorPosition(0, $top + $count + 1)
        Write-Host $hint -NoNewline -ForegroundColor DarkGray
    }

    [Console]::CursorVisible = $false
    $result = $null
    while ($null -eq $result) {
        & $draw
        $k = [Console]::ReadKey($true)
        switch ($k.Key) {
            'UpArrow'    { $sel = ($sel - 1 + $count) % $count }
            'DownArrow'  { $sel = ($sel + 1) % $count }
            'Home'       { $sel = 0 }
            'End'        { $sel = $count - 1 }
            'PageUp'     { $sel = 0 }
            'PageDown'   { $sel = $count - 1 }
            'Enter'      { $result = $sel }
            'RightArrow' { $result = $sel }
            'Escape'     { $result = $count - 1 }
            'LeftArrow'  { $result = $count - 1 }
            'Backspace'  { $result = $count - 1 }
            default {
                $c = [string]$k.KeyChar
                if ($c -eq '0') { $result = $count - 1 }
                elseif ($c.Length -eq 1 -and [char]::IsLetterOrDigit($c[0])) {
                    $p = $keys.IndexOf($c.ToUpper())
                    if ($p -ge 0 -and $p -lt $n) { $result = $p }
                }
            }
        }
    }
    $sel = $result
    & $draw
    [Console]::SetCursorPosition(0, $top + $count + 2)
    Write-Host ''
    if ($result -eq $count - 1) { return 0 }
    return ($result + 1)
}
catch { return 255 }
finally { try { [Console]::CursorVisible = $true } catch { } }
