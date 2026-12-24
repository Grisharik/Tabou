Third-party sources, built by `../../../build-proot.sh`:

- `proot/`: https://github.com/termux/proot, branch master of 2026-12-22, GPL-2.0 (`proot/COPYING`). Tests and pictures are left out. One change, of 2026-12-23: `src/extension/ashmem_memfd/ashmem_memfd.c` includes `<string.h>`. The build script also adjusts its own copy of `src/arch.h` and `src/GNUmakefile`.
- `talloc/`: `talloc.c` and `talloc.h` of talloc 2.4.2, https://talloc.samba.org, LGPL-3.0 (`talloc/COPYING.LESSER`). `replace.h` is ours and stands in for Samba's libreplace.

proot is a separate program that the app starts; it is not linked into it.
