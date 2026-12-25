# InstallXpress

Windows installer builder framework. Combines a C++ host layer, Lua scripting, and DuiLib UI to produce self-contained, single-EXE installers.

## Architecture

```
Install.lua (installation logic)
    ↓ installx.* API calls
LuaExtention.cpp (C++/Lua bridge, ~30 bindings)
    ↓ Win32 API
InstallXpress.cpp / MainFrame.cpp (process, registry, threading)
    ↓
DuiLib (UI) + 7z LZMA SDK (decompression)
```

## Build

```
mkdir build && cd build
cmake .. -DBUILD_PROJECTS=OFF
cmake --build .
```

Requires: MSVC, Windows SDK, Lua headers (`find_package(Lua)`).

Demo installers are under `projects/` and need their binary `.7z` resources present. Set `-DBUILD_PROJECTS=ON` to include them.

## Creating a New Installer Project

1. Copy `projects/TaijiMPC/Install/` as a template.
2. Edit `resource.h` — keep the conventional slot IDs from `InstallXpress.h`:

| Slot constant | ID  | Resource type  |
|---------------|-----|----------------|
| RESID_ICON    | 107 | IDI (icon)     |
| RESID_SKIN_XML| 131 | IDR (XML)      |
| RESID_LICENSE | 133 | IDR (text)     |
| RESID_SOFT1   | 134 | IDR INSTALLSOFT|
| RESID_LUA_SCRIPT | 135 | IDR LUA_SCRIPT |
| RESID_BACKGROUND | 138 | IDB (PNG)    |
| RESID_SOFT2   | 139 | IDR INSTALLSOFT|
| RESID_SOFT3   | 140 | IDR INSTALLSOFT|

   INSTALLSOFT IDs are a convention only: `FilePathUnzip` takes any list of them. An installer whose
   users choose components gives each component its own archive, as TaijiMPC6 does (IDs 150-199, ten
   per group of its component page; see its `resource.h` and `COMPONENTS` in its `Install.lua`).
3. Put your installation packages in `res/` and reference them in `Install.rc`.
4. Write `Install.lua`. The framework pre-loads these globals:
   - `HRootKey` — registry root key constants
   - `CSIDL` — shell special folder IDs
   - `RunBatchFile(path, waitSec)` — run a batch file via cmd.exe
   - `ErrorHint(msg)` — show error in UI label (override if needed)
5. Implement the required Lua callbacks:
   - `OnInitialize()` — window ready, load saved paths from registry
   - `OnButtonClick(name)` — button clicked
   - `OnSelChanged(name, selected)` — checkbox/radio changed
   - `OnUnzipProgress(notifyID, total, cur, totalBytes, curBytes)` — extraction progress
   - `PostSetup()` — called after all packages extracted
   - `QueryByKey(key)` — C++ asks Lua for a value

## Lua API Reference (`installx.*`)

### UI
| Function | Description |
|----------|-------------|
| `DuiProgress(ctrl, value, text)` | Set/get progress bar |
| `DuiText(ctrl, text\|resID)` | Set/get label text |
| `DuiVisible(ctrl, bool)` | Show/hide control |
| `DuiEnable(ctrl, bool)` | Enable/disable control |
| `DuiTabSelect(ctrl, index)` | Switch tab |
| `DuiOptionSelect(ctrl, bool, notify)` | Check/uncheck option; `notify=false` does not send selectchanged (no `OnSelChanged`) |
| `DuiAttribute(ctrl, attr, value)` | Set any skin XML attribute at run time (e.g. `foreimage`, `tooltip`) |
| `DuiSetBkImage(ctrl, desc)` | Set background image |
| `DuiTextColor(ctrl, color)` | Set text color (ARGB) |
| `DuiWindowPos(ctrl, x,y,w,h)` | Move/resize window |
| `DuiMessage(msg, wp, lp)` | PostMessage to window |

### File system
| Function | Description |
|----------|-------------|
| `FilePathExists(path)` | Check file/dir exists |
| `FilePathProbe(path)` | `"file"` or `"dir"` when the path is there; `false, win32Error` when it is not (`ERROR_FILE_NOT_FOUND` / `ERROR_PATH_NOT_FOUND` only); `nil, win32Error` when its attributes cannot be read (e.g. `ERROR_ACCESS_DENIED`), so it may be there |
| `FilePathMkdir(path)` | Create directories recursively |
| `FilePathDelete(path)` | Delete file or directory; read-only files are deleted too; a junction or link in the tree is removed itself, never followed |
| `FilePathSecure(path, usersCanRead[, privateSubdirs])` | Create `path` as needed and make it a directory only SYSTEM and Administrators can change (owner Administrators, protected DACL, Users read & execute when `usersCanRead`), for a LocalSystem service to run from; the names in `privateSubdirs` (e.g. `{"Data"}`) give Users no access at any point; refuses a junction on the way or inside, a directory another user owns, and in an existing path any file or directory another user owns: `false, path, win32Error` |
| `FilePathCreateInheriting(path)` | Create `path` and missing parents with inherited permissions; refuses a junction or a directory another user owns on the way: `false, path, win32Error` |
| `FilePathIsHardened(path)` | Whether `path` has exactly the permissions `FilePathSecure(path, true)` gives, or gave before it was interrupted; `nil, win32Error` when they cannot be read |
| `FilePathRestoreInheritance(path[, subdirs])` | Undo `FilePathSecure` on `path` and the listed subdirectories (relative, parents first): each whose DACL is still exactly one an installer wrote inherits from its parent again; any other is left as it is. Returns `count, failedPath, win32Error` (`nil, 0` when none failed). For third-party components, see `RestoreVendorDirectories` in `install_base.lua` |
| `FilePathAllowUsersModify(path, isDirectory)` | Let Users modify that file, or that directory and everything below it that still inherits, creating it when missing; its parent stays as it is. For what a program writes beside its executable; refuses links, hard linked files and parents another user owns: `false, path, win32Error` |
| `FilePathCopy(src, dst, overwrite)` | Copy file (returns `ok, win32Error`) |
| `FilePathMove(src, dst)` | Move/rename a file or directory without following symlinks (returns `ok, win32Error`) |
| `FilePathListFiles(dir)` | List immediate file names in `dir` (excluding subdirectories) |
| `FilePathListDirs(dir)` | List immediate subdirectory names in `dir` |
| `FileReadText(path)` | Read a UTF-8 text file (at most 4 MiB) into a string, or `nil, win32Error` (`ERROR_FILE_TOO_LARGE` when over limit) |
| `FileWriteText(path, content)` | Atomically write a UTF-8 text file (same-directory temp file + `FlushFileBuffers` + `MoveFileExW` replace), returning `true, 0` or `false, win32Error` |
| `HostVMSubvmNames(path, isFragment)` | List active `<subvm_info vmname="..."/>` names (ignores XML comments), or `nil` |
| `HostVMSubvmTypes(path, isFragment)` | List active subvm_info elements as `{vmname, vmtype}` pairs in order (`vmtype` "" when absent), or `nil` |
| `HostVMPyVmPaths(path, isFragment)` | List active `<subvm_info vmtype="py" vmpath="..."/>` values (ignores XML comments), or `nil` |
| `HostVMInfoAttribute(path, name[, element])` | An attribute of `keelhost.xml`/`hostvm.xml`'s `hostvm_info` (or specified `element`, e.g. `logcollector_info`) element as written there; `false` when the element lacks it, `nil` when the file cannot be read or is not a main config |
| `FilePathChoose(title, default)` | Browse folder dialog |
| `FilePathCreateShortCut(lnk, target, workdir, desc)` | Create shell shortcut |
| `FilePathGetSpecialLocation(csidl)` | Get special folder path |
| `FilePathUnzip(resIDs, dir, skipPrefixes)` | Async parallel extraction, at most 3 archives at a time in list order; also `FilePathUnzip(resID, dir[, notifyID])` for one archive. Called from the `RunAsyncPrepare` function, either form is queued and starts once that function returns. `FilePathUnzip(path, dir)` (an archive file) is not implemented and returns false |
| `PackageInfo(resID)` | `{size, entries}` of an embedded INSTALLSOFT 7z (unpacked bytes, from the header), nil if absent |
| `DiskFreeSpace(path)` | Free bytes on drive |

### Process
| Function | Description |
|----------|-------------|
| `ProcessExecute(cmd, hidden, waitSec)` | Run process (MSI-aware). `%VAR%` in `cmd` is expanded in the installer's own environment first, so never use it to write a command line meant to keep `%VAR%` (see `ServiceSetBinaryPath`) |
| `ProcessCaptureOutput(cmd[, waitSec])` | Run `cmd` exactly as given (no `%VAR%` expansion), hidden, in `waitSec` seconds in all, reading its output included (default 10, at most 600; the process tree is ended after that, and also once the program exits, so nothing it left behind keeps the pipe open). Returns `exitCode, output, truncated, readError, timedOut`: stdout/stderr (at most 64 KiB), whether it printed more, a Win32 error reading the pipe (0 when none), and whether the pipe was still open when the time was up; output is complete only when those are `false, 0, false`. Returns `nil, win32Error` when it could not be started, or `nil, 258` (`WAIT_TIMEOUT`) when it did not exit in time |
| `ProcessKill(name)` | Kill process by name |
| `ProcessStopAtPath(path)` | Terminate processes matching the executable path and wait for exit. Returns true on success or false and a Win32 error |
| `RunAsAdmin()` | UAC elevation |
| `SetupFailed(reason)` | Mark setup as failed (non-zero exit code); a silent `/s` install closes |
| `ServiceSetBinaryPath(name, binPath)` | Point service `name` at the command line `binPath`, stored exactly as given (`ChangeServiceConfigW`, REG_EXPAND_SZ ImagePath): `%VAR%` stays for the service control manager to expand when it starts the service. Every other setting stays. Returns `true` once it reads back exactly `binPath`, else `false, win32Error` (87 empty or NUL, 1113 invalid UTF-8, 1060 no such service, 13 read back differently) |
| `ServiceState(name)` | Windows service state: "running", "stopped", "start_pending", ... ; nil if no such service; `"unknown", win32Error` when it cannot be queried, which is neither stopped nor absent |
| `Sleep(ms)` | Wait `ms` milliseconds (at most 60000), e.g. between two `ServiceState` reads |

### Registry
| Function | Description |
|----------|-------------|
| `RegGetValue(root, path, key)` | Read registry value: REG_DWORD as a number, REG_SZ and REG_EXPAND_SZ (unexpanded) as a string of any length, nil otherwise; `key=""` only tests that the key exists |
| `RegGetDefaultValue(root, path)` | Read a key's default value (like RegGetValue), nil if missing |
| `RegQueryValue(root, path, name)` | Read a value with its type: `value, "dword"\|"sz"\|"expand_sz"` (unexpanded), `{strings}, "multi_sz"`, `false, "type<N>"` for other types; `nil, win32Error, "key"\|"value"` when it cannot be read (`ERROR_FILE_NOT_FOUND` means not there, any other error that it may be) |
| `RegSetValue(root, path, key, value)` | Write registry value: an integer as REG_DWORD, a string as REG_SZ, or REG_EXPAND_SZ when the value already is one (the system PATH) |
| `RegDeleteValue(root, path, key)` | Delete value |
| `RegDeleteKey(root, path, key)` | Delete key tree |

### System
| Function | Description |
|----------|-------------|
| `SysACP()` | Active code page (936 = Simplified Chinese) |
| `SysEnvSet(name, value)` | Set system environment variable |
| `SysPathAdd(path)` | Append to system PATH |
| `SysIsWin10OrLater()` | True if Windows 10+ |
| `SysGetArch()` | "x64" / "x86" / "arm64" |
| `SysGetArg(name)` | Command-line `/name=value` (also `-`/`--`): the value, true for a bare `/name`, nil if absent |
| `SysNetworkAvailable()` | True if internet connected |
| `SysGetInstalledSoftware(name)` | Installed version or nil |

### State persistence (checkpoint/resume)
| Function | Description |
|----------|-------------|
| `StateWrite(key, value)` | Write to per-installer state file |
| `StateRead(key)` | Read from state file (nil if absent) |
| `CheckpointSet(phase)` | Record current installation phase |
| `CheckpointGet()` | Read last checkpoint phase |

State is stored in `%TEMP%\InstallXpress\<version>.state` (INI format).

### Logging
| Function | Description |
|----------|-------------|
| `LogPrint(...)` | Write to log file (trace level) |

## Key source files

| File | Purpose |
|------|---------|
| `libsrc/InstallXpress/InstallXpress.h` | Public API + resource ID conventions |
| `libsrc/InstallXpress/InstallXpress.cpp` | Win32 utilities (process, UAC, dir delete) |
| `libsrc/InstallXpress/MainFrame.cpp` | DuiLib window + async/parallel extraction |
| `libsrc/InstallXpress/LuaExtention.cpp` | All Lua C bindings + embedded base library |
| `libsrc/InstallXpress/install_base.lua` | Source for the embedded base library |
| `libsrc/InstallXpress/UnZip7z.cpp` | 7z decompression with progress callbacks |
| `projects/TaijiMPC/Install/Install.lua` | Reference installation script |
| `projects/KeelBaseSetup/` | KeelBase installer: a KeelHost of its own (service KeelBase, ports 7820/7821) with the KeelBase module, packaged by `build_KeelBaseSetup.py` (see its README.md) |
