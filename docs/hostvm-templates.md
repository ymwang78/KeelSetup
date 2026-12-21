# TaijiMPC6 KeelHost templates

`InstallHostConfig()` and `InstallHostFragments()` run before service registration in `PostSetup()`.
When migrating a legacy HostVM site, `InstallHostConfig()` creates `.keelhost-migration.pending`
before writing `KeelHost/keelhost.xml`, backs up `subvm.db`, validates rewritten relative attributes
on a staging file via XmlLite, atomically writes `KeelHost/keelhost.xml` (`FileWriteText`), and
migrates relative `vmtype="py"` scripts plus sibling `*.py`/`*.ptl` helper modules from `HostVM\`
into `KeelHost\` (never overwriting files shipped in `KeelHost.7z`). `InstallHostFragments()` then
enumerates immediate files in `KeelHost/keelhost.d`: when no `.xml` files exist yet—or when
`.keelhost-migration.pending` is present from `InstallHostConfig()` or an interrupted earlier
migration—it copies missing `*.xml` fragments from `HostVM/keelhost.d` and `HostVM/hostvm.d` along
with any relative `vmtype="py"` scripts and sibling helper modules, removing
`.keelhost-migration.pending` only after all config, script, and fragment steps succeed. Once
migrated (no `.keelhost-migration.pending` and at least one `.xml` present), any `.xml` file (case
insensitive) preserves the entire existing configuration. Otherwise it copies `1xx-*.xml.template`
to `1xx-*.xml`, retaining templates and passing `true` as `FilePathCopy`'s `bFailIfExists` argument. A failed copy rolls back files created in this attempt,
including any partial failed copy, and aborts setup. A persistent `.keelhost-fragments.pending`
directory is created exclusively before template copying and removed only after successful
initialization or a verified clean rollback. If `.keelhost-fragments.pending` (or legacy
`.hostvm-fragments.pending`) remains, subsequent attempts abort before the existing XML check;
recover the generated files before removing this marker manually. Missing templates or enumeration
errors also abort setup.

`installx.FilePathListFiles(directory)` returns an array of immediate file names,
excluding directories. Failure returns `nil, win32Error`; an empty directory returns
an empty table. Names are UTF-8, like the other file APIs.

Run the Lua regression script from the repository root:
`lua tests/test_hostvm_templates.lua`.

Before copying, the installer parses `keelhost.xml` and template XML using Windows
XmlLite (DTD prohibited). Templates whose subvm names are all declared in the main
config are skipped, protecting legacy hostpy installations. Partial overlaps and
cross-template duplicate names fail before creating any files. XML comments do not
count as declarations. `HostVMSubvmNames(path, isFragment)` returns names or nil on
parse/read failure. `FilePathCopy` additionally returns the Win32 error code so
rollback never deletes a concurrent file on ERROR_FILE_EXISTS/ALREADY_EXISTS.

## Fragments for modules that are not installed

A migrated fragment whose `vmtype` no installed KeelHost module provides is kept as
`<name>.disabled` instead of `<name>.xml`. `CollectInstalledHostVmTypes()` works out which vmtypes
are provided the way the installed `KeelHost.exe` will when the service control manager starts the
host service. It follows `hostvm/hostvm_service.cpp` and `hostvm/module_registry.cpp`:

- The host version is what `KeelHost.exe version` prints (`3.26.12.2`), because the executable has
  no version resource. KeelHost compares each module's `min_host` with it.
- The search path starts with `KEELHOST_MODULE_PATH` as the service gets it. That comes from its
  own `Environment` value, or else from the system environment. Its ImagePath `--module-dir`
  arguments go in front, and a global `<env_var name="KEELHOST_MODULE_PATH">` in `keelhost.xml`
  replaces the result.
- Next come `<hostvm_info module_dir>` and then `KeelHost\modules`. `<module_info>` overrides apply
  in document order. The subdirectories of each directory are taken in the order KeelHost sorts
  them on Windows, by UTF-16 code unit, so `U+10000` comes before `U+E000`.
- A module that needs a newer host is left out without taking its name. A pinned one blocks its
  name instead.

The installer's own `KEELHOST_MODULE_PATH` is not the service's. When the two differ, the scan
logs a warning and evaluates both. A vmtype counts as provided when either evaluation provides it.

Anything the scan cannot settle makes it incomplete, and then no fragment is touched. This covers:

- a value, directory or manifest it cannot read (only "not found" means absent);
- an undeterminable host version;
- a manifest KeelHost would refuse, including one whose XML declaration is not a strict XML 1.0
  `<?xml version="1.x" [encoding=...] [standalone=...]?>` at the very start (`<?xml?>`, for one);
- `%VAR%` in the service's values;
- a DTD or an entity in the XML, or a declared encoding other than UTF-8 or US-ASCII.

A fragment that cannot be parsed, or that names a vmtype KeelHost blocks, is also left as it is.
When the service is moved from `HostVM.exe` to `KeelHost.exe`, it keeps exactly the
`--module-dir` arguments the scan relied on, written as the old ImagePath wrote them, `%VAR%`
included. The new command line goes to the service control manager through
`installx.ServiceSetBinaryPath` (`ChangeServiceConfigW`), never through `ProcessExecute`, which
would expand `%VAR%` in the installer's own environment. It is checked before it is written, and
must read back exactly as written. Otherwise the old ImagePath is put back and setup fails, and the
paused service runs the old command line again. The old ImagePath is only ever written over a
command line that still runs `KeelHost.exe` (the one setup wrote, or one read back from it with
other arguments). The ImagePath is read again right before it is written back. One that points at
another executable by then, or cannot be read, is left exactly as it is. The service is then not
started by setup or by the restore of the paused services, and setup fails with the conflict.

Before PostSetup configures and starts the host service, it reads again what the service is started
with: its ImagePath and the type it is stored as, `KEELHOST_MODULE_PATH` from its `Environment` and
from the system environment, and `keelhost.xml`. It does this whether the service runs `HostVM.exe`
or already runs `KeelHost.exe`. Each value is compared as it was read: not there, there (its type
and value), or not settled (a read error with its stage and Win32 error, a type it cannot have,
`KEELHOST_MODULE_PATH` set twice in the `Environment`, `%VAR%`). A value that cannot be read
therefore never compares equal to one that is not there.

- Nothing changed since the scan, and everything settled: nothing to do.
- The same executable with other `--module-dir` arguments, another `KEELHOST_MODULE_PATH` or
  `keelhost.xml`, a value read in another way (it could be read at the scan and cannot now, or the
  other way round), or a value that cannot be settled now: the modules are scanned again. A scan
  that cannot settle them puts back every fragment this setup disabled. Every fragment this setup
  migrated, kept or disabled gets the state the new scan calls for. One it disabled is put back
  when the new scan finds its modules or cannot settle them; one it left active is disabled when
  the new scan finds a vmtype of it missing. The finish page lists the fragments disabled after
  that. A fragment that cannot be put back or disabled fails setup.
- Another executable: setup fails, and the service is neither changed nor started.

The legacy `HostVM\HostVM.exe` and `hostctrl.exe`, and pyhostvm in WinPy313, stay until the host
service runs `KeelHost.exe` and its start is confirmed. A start command that returns successfully is
not enough: `ProcessExecute` only reports how waiting for the command went. After switching a service
from `HostVM.exe`, setup waits while the service control manager reports it starting (20 polls of
500 ms at most), and reads the ImagePath again at every poll. Only a service reported `running` from
`KeelHost.exe` is taken as started.

If `KeelHost.exe` does not start (it stops, or is still starting when the wait ends), the service is
stopped if needed, the old ImagePath is put back, and the paused service runs the old `HostVM.exe`
again; one that was stopped stays stopped. That happens only while the ImagePath still runs
`KeelHost.exe`. It is read again before the service is stopped and once it has stopped, right before
the old one is written back. One changed by anything else at any of these points is neither put
back nor started. If a legacy file cannot be removed once `KeelHost.exe` runs, setup fails, and the
service keeps running.

A host service that already runs `KeelHost.exe` keeps the convention of every service set up again:
it is handed over while still starting after a start command that succeeded. Legacy files left over
from an earlier version are removed only once it runs.
