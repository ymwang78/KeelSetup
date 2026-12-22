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
included. The service control manager stores the new command line as `REG_EXPAND_SZ`, so `%` in
arguments read from a `REG_SZ` ImagePath, taken literally so far, would be expanded from then on:
such an ImagePath is refused before anything is written. The new command line goes to the service control manager through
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
  that. A fragment that cannot be put back or disabled fails setup, and so does a value that keeps
  changing while the modules are scanned again. The fragments may then not match what the service
  is started with, so it is left as found: not started, by setup or by the restore of the paused
  services, whatever executable it runs. The other paused services are restored as usual.
- Another executable: setup fails, and the service is left exactly as found: neither changed nor
  started, by setup or by the restore of the paused services.
- A registration gone since the scan (the legacy `HostVM` one, removed after setup stopped it),
  one the scan read running an executable setup may configure (see below): nothing can be compared
  until it is registered again. It is registered again first, with the
  `--module-dir` arguments of the registration that went, and the meaning the registry type of its
  ImagePath gave them. One whose ImagePath could not be read gives none that can be kept, and `%`
  in arguments read from a `REG_SZ` ImagePath is refused as above, both before anything is
  registered, and setup fails. Before it starts, the service registered again is
  compared in the same way, as it is now: its ImagePath, its `Environment`, the system environment
  and `keelhost.xml`. A fragment that cannot be put back or disabled then fails setup, with the
  service not started. A service that something else registers meanwhile is refused.
- A registration the scan read running any other executable, or one whose executable cannot be
  read (then or now): refused as the scan is confirmed, before anything is read again, whatever it
  is by now, also when it is gone. Nothing is registered, written, started (by setup or by the
  restore) or removed, and setup fails. None of its `--module-dir` arguments are carried over.

The executable the service may run is fixed before any of this is read again, and is never taken
from a later read or from a repeated scan. It is `KeelHost.exe` once setup has registered the
service, or when the scan found it not registered (`service install` registers that). Otherwise it
is the executable the scan read, and only when that is `KeelHost.exe` (or the legacy `HostVM.exe` of
the `HostVM` service) and the executable setup paused the service running. Every read compares the
ImagePath with it before anything else, also when nothing else changed, and so does every repeated
scan. A repeated scan that finds another executable, or an ImagePath it cannot read, changes no
fragment and keeps nothing it read: what setup compares with and writes from stays what the last
scan of the right service read. Any scan keeps the `--module-dir` arguments it read for setup to
write (to the service, or to one registered again once it is gone) only from such an executable.

Setup goes by what the confirmation accepted: the executable fixed before anything was read, and
everything read then. That holds whether or not the `--module-dir` arguments could be parsed. As
the confirmation returns, the service is read once more:

- As accepted: setup goes on from that read. Only `KeelHost.exe` is started as it is, and only the
  legacy `HostVM.exe` of the `HostVM` service, the one setup paused, is switched to `KeelHost.exe`.
  Any other executable is never taken for the legacy one because it is not `KeelHost.exe`, also
  when there was no scan to confirm. A command line whose `--module-dir` arguments cannot be
  parsed is not switched, so nothing is written that would drop them.
- Another executable, or none that can be read (`KeelHost.exe` or the legacy `HostVM.exe`
  included, when it is not the one accepted), or registered when the confirmation found it not
  registered: it is left as found and setup fails, as above.
- The same executable with another ImagePath, `Environment`, system environment or `keelhost.xml`,
  or gone: it is confirmed again, so the modules are scanned again and the fragments follow (or
  the registration is taken as gone), and it is read once more. The service never starts with
  fragments decided for another command line. Still changing after the third confirmation, setup
  fails, with the service left as found as above.

A service registered again here is read once more in the same way after its own confirmation. That
read must find it registered, with an ImagePath that can be read and runs the `KeelHost.exe` that
`service install` registered, whether or not there was a scan to confirm. Right before the start,
whichever way the service got there (started as it is, switched, or registered again), its
ImagePath is read once more. It must still be exactly the command line the fragments were
reconciled with: the one confirmed (started as it is, or registered again), or the one written and
read back (switched). Running another executable, or the same `KeelHost.exe` with `--module-dir`
arguments added or removed meanwhile, it is left as found and setup fails.

To register the service again, setup runs `KeelHost.exe service install` and checks its result,
then reads the ImagePath back. It must be the command line `service install` registers:
`KeelHost.exe` (quoted when its path holds a space), then `daemon <name>`. Otherwise (the command
failed, the ImagePath cannot be read, or another program has the name) nothing is written over it,
the service is not started, nothing is removed, and setup fails with the conflict. `--module-dir`
arguments are written only over the command line setup read just before: the ImagePath is read
again right before every write.

The legacy `HostVM\HostVM.exe` and `hostctrl.exe`, and pyhostvm in WinPy313, stay until the host
service runs `KeelHost.exe` and its start is confirmed. A start command that returns successfully is
not enough: `ProcessExecute` only reports how waiting for the command went. After switching a service
from `HostVM.exe`, setup waits while the service control manager reports it starting (20 polls of
500 ms at most), and reads the ImagePath again with every state. Only a service reported `running`
from `KeelHost.exe` is taken as started, and the handover reads its ImagePath once more. An
ImagePath that runs another executable (or cannot be read) at any of these reads is a conflict, not
a failed start. The service is left exactly as found: not stopped, not switched back, not started
by setup or by the restore. Nothing is removed, and setup fails with the conflict.

If `KeelHost.exe` does not start (it stops, or is still starting when the wait ends), the service is
stopped if needed, the old ImagePath is put back, and the paused service runs the old `HostVM.exe`
again; one that was stopped stays stopped. That happens only while the ImagePath still runs
`KeelHost.exe`. It is read again right before the service is stopped (whether or not setup paused
it), and once it has stopped, right before the old one is written back. One changed by anything else at any of these points is neither put
back nor started. If a legacy file cannot be removed once `KeelHost.exe` runs, setup fails, and the
service keeps running.

A host service that already runs `KeelHost.exe`, or was registered again, keeps the convention of
every service set up again: it is handed over while still starting after a start command that
succeeded. With legacy executables left over from an earlier version, setup first waits for it in
the same way. The record of the paused service is kept meanwhile, and the ImagePath is read with
every state.

- Running from `KeelHost.exe` at every read: it is handed over, and the leftovers go.
- Stopped, or in another state a start does not lead to: setup fails and the leftovers are kept.
  The restore starts it once more.
- Another executable at any read, even if `KeelHost.exe` is back by the next: it is left as found
  and not started again. Setup fails and the leftovers are kept.
- Still starting when the wait ends: the handover's read decides. Still starting then, it is handed
  over after a start command that succeeded, and the leftovers stay for a later setup. Stopped, or
  in another state a start does not lead to: setup fails and the leftovers are kept, whether or not
  setup paused the service.

Without leftovers there is no wait, and the handover's read decides alone. A service setup did not
pause that it finds stopped, or in another state a start does not lead to, fails setup; one setup
paused is started once more by the restore, which reports it when it does not run. A service
handed over while still starting is read once more before what is left of pyhostvm goes, and one
that has stopped by then fails setup as well.
