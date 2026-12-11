# TaijiMPC6 KeelHost templates

`InstallHostFragments()` runs before service registration in `PostSetup()`.
It enumerates immediate files in `KeelHost/keelhost.d`. When migrating a legacy HostVM site whose
`KeelHost/keelhost.d` has no `.xml` files yet—or when a prior interrupted migration left the
`.keelhost-migration.pending` directory marker—existing `*.xml` fragments from `HostVM/keelhost.d`
and `HostVM/hostvm.d` are copied in without overwriting (along with any relative `vmtype="py"`
scripts referenced by `<subvm_info vmpath="..."/>`), removing `.keelhost-migration.pending` only
after all legacy fragments succeed. Once migrated (no `.keelhost-migration.pending` and at least
one `.xml` present), any `.xml` file (case insensitive) preserves the entire existing configuration.
Otherwise it copies `1xx-*.xml.template` to `1xx-*.xml`, retaining templates and passing `true` as
`FilePathCopy`'s `bFailIfExists` argument. A failed copy rolls back files created in this attempt,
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
