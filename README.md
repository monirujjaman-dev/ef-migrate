# ef-migrate

EF Core migration helper for solutions with several DbContexts, driven by env files.

## Setup

1. Copy `ef-migrate.bat`, `ef-migrate.env` (and optionally `ef-migrate.Production.env`) to your solution root.
2. Edit `ef-migrate.env`: set `PROJECT`, `STARTUP_PROJECT`, `CONTEXTS` and the `CTX_<alias>_*` entries.
3. Copy `ef-migrate.local.env.example` to `ef-migrate.local.env` for local connection strings (git-ignored).
4. Run `ef-migrate tool` once if `dotnet ef` isn't installed.
5. Check the result with `ef-migrate config`.

## Interactive menu

Run `ef-migrate` with no arguments, or double-click it, to open the menu. `ef-migrate -e Production` opens it on that environment.
Move with **Up/Down** (Home/End also work) and press **Enter** to select. **Esc**, **Left** or **Backspace** goes back.
The hotkeys (1-9, A-Z, 0) still pick an item directly. The only thing you type is the name for **Add migration**.
The main menu remembers your last choice, and the environment menu starts on the current environment.

The arrow-key menu is drawn by a small PowerShell block embedded at the end of `ef-migrate.bat` (no extra file).
If PowerShell is unavailable, blocked, or input is redirected, it falls back to the `choice` single-key menu.
Set `MENU_STYLE=keys` in `ef-migrate.env` to always use the single-key menu.

```
 ======================================================
   EF Core Migrations
 ======================================================
   Environment : Development
   Contexts    : app,identity,audit
 ======================================================

 What do you want to do?

   1. Update database
   2. Add migration
   ...
   D. Change environment
   0. Quit
```

- **Context**: you pick "All contexts" or one context. With only one context configured, this step is skipped.
- **Update / Script with one context**: it reads the context's migrations, shows them newest first with Pending status, and you pick a target.
- **Environment**: it finds `ef-migrate.<ENV>.env` files next to `ef-migrate.env` and lists those environments.
- **Update / Remove / Drop**: you get a summary and a final **Run / Dry run / Cancel** menu.
  Dropping in a protected environment also asks you to type the environment name.
- Each action runs the CLI command shown below, so the menu and the CLI behave the same.

## Config layering

```
ef-migrate.env  ->  ef-migrate.<ENV>.env  ->  ef-migrate.local.env  ->  ef-migrate.<ENV>.local.env
```

`<ENV>` comes from `-e`, then the OS variable `MIGRATE_ENV`, then `MIGRATE_ENV` in `ef-migrate.env`.
The environment name is also exported as `ASPNETCORE_ENVIRONMENT` / `DOTNET_ENVIRONMENT`, so the
startup project loads the matching `appsettings.<ENV>.json`. Every key is exported as an
environment variable, so `ConnectionStrings__Default=...` in an env file overrides appsettings.

## Commands

| Command | What it does |
|---|---|
| `ef-migrate add NAME [-c ctx]` | Add a migration (uses `CTX_<alias>_OUTPUT_DIR` / `_NAMESPACE`) |
| `ef-migrate remove [-f]` | Remove the last migration (`-f` also reverts it in the database) |
| `ef-migrate update [TARGET]` | Apply migrations; `TARGET` = migration name or `0` (needs a single `-c`) |
| `ef-migrate list` | List migrations and applied status |
| `ef-migrate script [FROM] [TO]` | SQL script per context into `SCRIPT_OUTPUT_DIR` (idempotent by default) |
| `ef-migrate bundle` | `efbundle` per context into `BUNDLE_OUTPUT_DIR` |
| `ef-migrate check` | Non-zero exit if the model has changes that need a migration (EF Core 8+) |
| `ef-migrate info` / `drop` / `contexts` / `config` / `tool` / `help` | |

Options: `-e ENV`, `-c CTX`, `--config FILE`, `-y`, `-n` (dry run), `-f`, `--no-build`, `-v`, and `--` to pass the rest straight to `dotnet ef`.

`-c` takes an alias, a DbContext class name, `all`, or a **quoted** list (`-c "app identity"`).
Commas split arguments in cmd, so `-c app,identity` won't work.

## Examples

```bat
ef-migrate add AddOrders -c app
ef-migrate update
ef-migrate update -e Staging
ef-migrate update 0 -c identity -e Development
ef-migrate script -e Production
ef-migrate bundle -e Production -y
ef-migrate list -c "app audit"
ef-migrate update -n
```

## Notes

- Exit code is non-zero on any failure, so it works in CI (`ef-migrate check`, then `ef-migrate update -e Production -y`).
- `update`, `remove` and `drop` ask for confirmation in `PROTECTED_ENVS`. `drop` there asks you to type the environment name. `-y` skips the prompts.
- Avoid `&`, `%`, `^` and `"` in paths and values, since cmd treats them specially.
- `CTX_<alias>_CONNECTION` is passed on the command line, so other local processes can see it. Prefer `ConnectionStrings__*` variables where your app supports them.
