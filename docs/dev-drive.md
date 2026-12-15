# Dev Drive

On Windows, `D:` is a [Dev Drive](https://learn.microsoft.com/windows/dev-drive/): a ReFS volume inside a dynamically expanding VHDX, `C:\DevDrive.vhdx`, with a virtual size of 1 TiB. `.chezmoiscripts/00-nt/050-dev-drive` creates it and registers the `MountDevDrive` task, which attaches it at every boot. Repositories (`~/repositories` links to `D:\repositories`) and package caches (`060-dev-caches`, `212-scoop-dev-drive`, `065-tool-homes`) live on it.

What follows holds for Windows 11 build 26300 with ReFS 3.14, measured on a machine whose `C:` is a 924 GiB NTFS volume on an NVMe SSD, with BitLocker on.

## What a Dev Drive gives

- **Defender's performance mode:** files opened on a trusted Dev Drive are scanned after the open completes, instead of during it. Microsoft offers it [only on a Dev Drive](https://learn.microsoft.com/defender-endpoint/microsoft-defender-endpoint-antivirus-performance-mode); an NTFS volume such as `C:` isn't eligible.
- **A filter allow-list:** only antivirus filters and the ones `fsutil devdrv setfiltersallowed` names attach to it. `050-dev-drive` sets the list.
- **Block cloning:** a copy within the volume shares clusters instead of copying them (Windows 11 24H2 and later).
- **No 8.3 short names,** which ReFS doesn't create.

On `C:`, the nearest thing to performance mode is a [contextual exclusion](https://learn.microsoft.com/defender-endpoint/microsoft-defender-antivirus-exclusions-overview#contextual-exclusions) with `ScanTrigger:OnAccess`. That isn't the same: files there aren't scanned on access at all, and only a full scan would reach them later.

## The dynamic VHDX's shortcomings

- **The file only grows.** A dynamic VHDX allocates its file a 32 MiB block at a time, and nothing gives a block back (next item). The file stays at its high-water mark: 219.91 GiB for 114 GiB of data on the machine above. That mark is bounded only by the virtual size of 1 TiB, which is larger than `C:`.
- **No compaction reclaims anything.** A disk attached on the host never marks a block unmapped in its block table, so `Optimize-VHD` finds nothing in any mode. The comment above `MountDevDrive` in `050-dev-drive` gives the details and the modes tried.
- **TRIM never reaches the SSD.** A dynamic VHDX attached on the host, by `Mount-VHD` or `Mount-DiskImage`, passes none of the TRIMs from the file system inside it down to `C:`. That holds for the TRIMs ReFS sends as files are deleted and for `Optimize-Volume -ReTrim`, with ReFS or NTFS inside. So the space ReFS frees stays valid data to the SSD: it gets less room for garbage collection, for as long as ReFS doesn't write there again.
- **Optimize Drives can only make it bigger.** Its slab consolidation moves data into slabs the file may not hold yet, and the slabs it empties stay in the file. A retrim of `D:` changes nothing on `C:`.
- **It can't be made smaller or fixed in place.** `Resize-VHD` shrinks a VHDX only down to its minimum size, which is the whole 1 TiB, because the partition fills the disk and [ReFS volumes can't shrink](https://learn.microsoft.com/windows-server/storage/refs/refs-overview#feature-comparison). `Convert-VHD -VHDType Fixed` copies into a new file of the full virtual size. Any smaller, or fixed, Dev Drive is a new one, with its files copied across.

## What does pass TRIM

- **A fixed-size VHDX, attached on the host the same way, passes its TRIMs down** as [file-level trims](https://learn.microsoft.com/windows-hardware/drivers/ifs/fsctl-file-level-trim). That is the mechanism Microsoft describes as letting "a virtual disk file ... remain allocated at a fixed size while trimming physical storage." This was measured with NTFS inside a 4 GiB fixed VHDX: the TRIMs of deleting 1 GiB of files, and of a retrim, each reached `C:`. Its file is allocated in full when it's created, so its size is fixed rather than growing, and it sits inside `C:`'s BitLocker like the dynamic one.
- **A fixed VHD (the older format) sent no file-level trims.** Microsoft's [thin provisioning page](https://learn.microsoft.com/windows-hardware/drivers/storage/thin-provisioning#storage-space-reclamation-using-the-unmap-command) says a VHD sends DSM TRIM straight to the device, which NTFS's counters wouldn't count.
- **A Dev Drive on its own partition** has ReFS send its TRIMs to the drive directly, with no file in between. It takes space shrunk from `C:`. BitLocker has to be turned on for it separately; it can unlock automatically because `C:` is BitLocker-protected. On a disk laid out like this one, it would sit between `C:` and the WinRE partition.

## Checking it

- **Which TRIMs reach `C:`:**
  - **The counters:** NTFS counts the file-level trims it receives in `NTFS_STATISTICS_EX`'s `FileLevelTrimCount` and `FileLevelTrimByteCount`. They are read through `FSCTL_FILESYSTEM_GET_STATISTICS_EX` (`CTL_CODE(FILE_DEVICE_FILE_SYSTEM, 227, METHOD_BUFFERED, FILE_ANY_ACCESS)` in the SDK's `winioctl.h`), on a `\\.\C:` handle that an administrator opens with `GENERIC_READ`. Read them before and after deleting files or retrimming.
  - **The documentation is stale on that call.** `fsutil fsinfo statistics` prints none of these counters. The structure is 0x1F0 bytes in the 10.0.26100.0 SDK, where Learn's example says 0x1D8. Build 26300 returns a single aggregated block, longer still, not one copy per processor as documented. The counters' offsets are the same in all three.
  - **A read test can't tell you.** With BitLocker on `C:`, a deallocated range reads back as decrypted noise, never zeros.
- **What the VHDX holds:**
  - **The block table:** the file's BAT gives each 32 MiB block's state. Read it only with the disk detached; while it's attached, the copy on disk lags behind until the disk is detached.
  - **What ReFS uses:** `FSCTL_GET_VOLUME_BITMAP` works on ReFS, from an administrator's `GENERIC_READ` handle.
- **Each boot's mount:** the Application event log, source `MountDevDrive`: event 3 for a mount and how many seconds after boot `D:` appeared, event 4 for a failure.
