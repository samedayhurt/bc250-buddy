# Third-party code

Files in this directory are **not** covered by this repository's MIT
[LICENSE](../LICENSE). They are vendored community tools, redistributed here so
that `./install.sh cu` works without sending you off to find a file, and so the
exact version this repo was tested against is pinned.

---

## `bc250-cu-live-manager.sh`

| | |
|---|---|
| **Purpose** | Reads/writes the BC-250 `gfx1013` registers that control CU enumeration and WGP dispatch, via `umr` |
| **Author** | **Unknown.** The file contains no author, no copyright line, no version, and no upstream URL. |
| **License** | **None stated.** No SPDX identifier, no LICENSE, no permission grant anywhere in the file. |
| **Origin** | Circulated in the BC-250 community ([Discord](https://discord.com/invite/8eZfFWhczz) / [Telegram](https://t.me/BC250public)). Its own header describes it as a "BC-250 live CU/WGP manager for CachyOS" and refers to "the known-working CachyOS unlock sequence". |
| **Version pinned here** | `sha256:9443d292f7c06378354119eb77a6661f90ec10749bf4c5d5d95291c44150101c` (38969 bytes) |

Verify the copy in this repo matches what was tested:

```bash
sha256sum third-party/bc250-cu-live-manager.sh
```

### What we checked before vendoring it

This is 39 KB of bash that runs as root and writes GPU registers, so it was
audited rather than trusted:

- Parses cleanly under `bash -n`.
- **No network access** — no `curl`, `wget`, `/dev/tcp`, or any fetch.
- **No `eval`**, no `base64 -d`, no obfuscation.
- Register writes are confined to three documented registers:
  `mmCC_GC_SHADER_ARRAY_CONFIG`, `mmSPI_PG_ENABLE_STATIC_WGP_MASK`,
  `mmRLC_PG_ALWAYS_ON_WGP_MASK`.
- It carries its own safety disclaimer and requires either an interactive
  acknowledgement or `--yes` before any write.

That is a code review, not an endorsement. It can freeze your GPU. Read it
yourself before running it.

### If you would rather not have it here

Nothing else in the repo depends on it. Delete it and the `cu` module falls back
to asking you for a path:

```bash
rm -rf third-party/
BC250_CU_MANAGER=/your/own/copy.sh ./install.sh cu
```

### Attribution

If you wrote this, or know who did, please open an issue — it should be credited
and licensed properly, and we would rather link to an upstream than vendor a
copy.
