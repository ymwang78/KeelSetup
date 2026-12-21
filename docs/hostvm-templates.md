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
paused service runs the old command line again. The legacy `HostVM\HostVM.exe` stays until the
service runs `KeelHost.exe`.
